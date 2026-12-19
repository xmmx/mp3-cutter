import Foundation
import Testing
@testable import MP3CutterCore

private let planRate = 44100.0

@Suite struct PlaybackTests {
    @Test func plainSelectionIsOneStraightSegment() {
        var state = EditState(sourceDuration: 10)
        state.selection = TimeRange(start: 2, end: 5)
        let timeline = state.timeline
        let items = PlaybackPlanner.items(timeline: timeline, sampleRate: planRate, from: 0, to: 3 * 44100)
        #expect(items == [PlaybackPlanner.Item.segment(sourceStart: 88200, frames: 132300)])
    }

    @Test func fadesBecomeRenderedStretches() {
        var state = EditState(sourceDuration: 10)
        state.selection = TimeRange(start: 2, end: 5)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 0.5)
        state.fades.fadeOut = Fade(isEnabled: true, duration: 1.0)
        let timeline = state.timeline
        let items = PlaybackPlanner.items(timeline: timeline, sampleRate: planRate, from: 0, to: 3 * 44100)
        #expect(items.count == 3)
        #expect(items[0] == PlaybackPlanner.Item.processed(outputStart: 0, frames: 22050))
        #expect(items[1] == PlaybackPlanner.Item.segment(sourceStart: 110250, frames: 66150))
        #expect(items[2] == PlaybackPlanner.Item.processed(outputStart: 88200, frames: 44100))
    }

    @Test func crossfadeStretchIsRenderedOnce() {
        var state = EditState(sourceDuration: 10)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 4, end: 6)
        state.fades.crossfadeDuration = 0.01
        let timeline = state.timeline
        let items = PlaybackPlanner.items(timeline: timeline, sampleRate: planRate, from: 0, to: 8 * 44100)
        let overlap = Int64(0.01 * planRate)
        let head: Int64 = 4 * 44100
        #expect(items.count == 3)
        #expect(items[0] == PlaybackPlanner.Item.segment(sourceStart: 0, frames: head - overlap))
        #expect(items[1] == PlaybackPlanner.Item.processed(outputStart: head - overlap, frames: overlap))
        #expect(items[2] == PlaybackPlanner.Item.segment(sourceStart: 6 * 44100 + overlap, frames: head - overlap))
    }

    @Test func rangeInsideAFadeIsRenderedFromThatOffset() {
        var state = EditState(sourceDuration: 10)
        state.selection = TimeRange(start: 2, end: 5)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 1.0)
        let timeline = state.timeline
        let items = PlaybackPlanner.items(timeline: timeline, sampleRate: planRate, from: 44100 / 2, to: 44100)
        #expect(items == [PlaybackPlanner.Item.processed(outputStart: 22050, frames: 22050)])
    }

    @Test func previewRenderingMatchesExportRendering() throws {
        let fixture = try makeLosslessFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.seconds)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 1.0, end: 2.0)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 0.3)
        state.fades.fadeOut = Fade(isEnabled: true, duration: 0.4)
        state.fades.crossfadeDuration = 0.01
        let timeline = state.timeline
        let whole = try TestSupport.renderAll(timeline, source: fixture.source)

        // The player renders short pieces on demand; each must be the same
        // samples the exporter writes for that stretch.
        let sampleRate = fixture.source.sampleRate
        let items = PlaybackPlanner.items(timeline: timeline, sampleRate: sampleRate, from: 0, to: Int64(whole[0].count))
        #expect(items.reduce(Int64(0)) { $0 + $1.frameCount } == Int64(whole[0].count))
        var outputPosition: Int64 = 0
        for item in items {
            switch item {
            case .processed(let outputStart, let frames):
                let piece = try #require(try PcmProcessor.render(timeline: timeline, source: fixture.source, from: outputStart, to: outputStart + frames))
                let rendered = Array(UnsafeBufferPointer(start: piece.floatChannelData![0], count: Int(piece.frameLength)))
                let range = Int(outputStart)..<(Int(outputStart) + Int(frames))
                #expect(rendered == Array(whole[0][range]))
            case .segment(let sourceStart, let frames):
                // Streamed as is: output samples equal the source samples at that offset.
                for offset in stride(from: 0, to: Int(frames), by: 997) {
                    #expect(whole[0][Int(outputPosition) + offset] == fixture.samples[0][Int(sourceStart) + offset])
                }
            }
            outputPosition += item.frameCount
        }
    }

    @MainActor
    @Test func playerStartsAndStops() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        let engine = PlayerEngine()
        try engine.load(url: fixture.url)
        var state = EditState(sourceDuration: fixture.decodedDuration)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 0.2)
        do {
            try engine.play(timeline: state.timeline, range: TimeRange(start: 0, end: 1.0))
        } catch {
            return // No audio device on this machine; the rest is covered elsewhere.
        }
        #expect(engine.status == .playing)
        engine.pause()
        #expect(engine.status == .paused)
        try engine.resume()
        #expect(engine.status == .playing)
        engine.stop()
        #expect(engine.status == .idle)
    }

    /// Replacing the queue stops the player node, which makes AVFoundation
    /// report the old queue as played back. That report must not end the new
    /// playback: this is "pause, play again", a seek and an edit made while playing.
    @MainActor
    @Test func playbackSurvivesItsOwnQueueBeingReplaced() async throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        let engine = PlayerEngine()
        try engine.load(url: fixture.url)
        let state = EditState(sourceDuration: fixture.decodedDuration)
        let range = TimeRange(start: 0, end: 5.0)
        do {
            try engine.play(timeline: state.timeline, range: range)
        } catch {
            return // No audio device on this machine; the rest is covered elsewhere.
        }
        let play = { try engine.play(timeline: state.timeline, range: range) }
        // Each starts a new queue; the first one only pauses, to set the next up.
        let steps: [() throws -> Void] = [
            { engine.pause() },
            play,
            { engine.pause(); try play() },
            { try engine.seek(to: 1.0) },
            { try engine.play(timeline: state.timeline, range: range, from: 2.0) },
        ]
        for (index, step) in steps.enumerated() {
            try step()
            try await Task.sleep(for: .milliseconds(350))
            // A stale report would have stopped the playback within milliseconds.
            #expect(engine.status == (index == 0 ? .paused : .playing), "step \(index)")
        }
        engine.stop()
        #expect(engine.status == .idle)
    }
}

@Suite struct DocumentLoaderTests {
    @Test func loadBuildsWaveformAndFrameMap() async throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        let reported = ProgressLog()
        let document = try await DocumentLoader.load(url: fixture.url) { reported.append($0) }

        #expect(document.canCutLosslessly)
        #expect(abs(document.duration - 6) < 0.1)
        #expect(document.channelCount == 2)
        #expect(document.mp3?.decoderLeadIn == 576)
        #expect(document.summary.contains("44"))
        #expect(document.peaks.frameCount == document.decodedFrameCount)
        #expect(document.peaks.levels.count > 1)
        #expect((0.1..<1).contains(document.peaks.peak))
        #expect(reported.last == 1)
        let middle = document.peaks.extremum(frames: 44100..<(44100 + 4000))
        #expect(middle != nil)
        #expect(middle!.upperBound > 0.1)
        #expect(document.peaks.extremum(frames: 10_000_000..<10_000_100) == nil)
    }
}

/// Collects progress values from a background thread.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func append(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
    var last: Double? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }
}

private extension PlaybackPlanner.Item {
    var frameCount: Int64 {
        switch self {
        case .segment(_, let frames): frames
        case .processed(_, let frames): frames
        }
    }
}
