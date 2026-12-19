import AVFoundation
import Foundation
import Testing
@testable import MP3CutterCore

@Suite struct AudioPipelineTests {
    @Test(arguments: FadeCurve.allCases)
    func fadeCurvesRunFromSilenceToFullVolume(curve: FadeCurve) {
        #expect(curve.gain(progress: 0) == 0)
        #expect(abs(curve.gain(progress: 1) - 1) < 1e-9)
        var previous = -1.0
        for step in 0...100 {
            let gain = curve.gain(progress: Double(step) / 100)
            #expect(gain >= previous - 1e-12)
            #expect((0...1).contains(gain))
            previous = gain
        }
        // Out-of-range progress must not produce negative or amplifying gain.
        #expect(curve.gain(progress: -0.5) == 0)
        #expect(curve.gain(progress: 1.5) == 1)
    }

    @Test func keepSelectionCopiesSamplesExactly() throws {
        let fixture = try makeLosslessFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.seconds)
        state.selection = TimeRange(start: 1.0, end: 2.0)
        let out = try TestSupport.renderAll(state.timeline, source: fixture.source)
        #expect(out[0].count == pipelineRate)
        #expect(Array(out[0].prefix(2000)) == Array(fixture.samples[0][pipelineRate..<(pipelineRate + 2000)]))
        #expect(Array(out[1].suffix(2000)) == Array(fixture.samples[1][(2 * pipelineRate - 2000)..<(2 * pipelineRate)]))
    }

    @Test func fadeInAndOutMatchTheCurve() throws {
        let fixture = try makeLosslessFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.seconds)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 0.5)
        state.fades.fadeOut = Fade(isEnabled: true, duration: 0.75)
        state.fades.curve = .smooth
        let out = try TestSupport.renderAll(state.timeline, source: fixture.source)
        #expect(out[0].count == fixture.samples[0].count)

        for frame in [0, 100, pipelineRate / 4, pipelineRate / 2 - 1] {
            let expected = Float(FadeCurve.smooth.gain(progress: Double(frame) / Double(pipelineRate) / 0.5))
            #expect(abs(out[0][frame] - fixture.samples[0][frame] * expected) < 1e-6)
        }
        let start = Int(3.0 * Double(pipelineRate))
        for offset in [0, 10, pipelineRate * 3 / 4 - 1] {
            let frame = start - offset - 1
            let expected = Float(FadeCurve.smooth.gain(progress: Double(offset + 1) / Double(pipelineRate) / 0.75))
            #expect(abs(out[1][frame] - fixture.samples[1][frame] * expected) < 1e-6)
        }
        // Middle is untouched.
        #expect(out[0][pipelineRate] == fixture.samples[0][pipelineRate])
    }

    @Test func crossfadeMixesBothSides() throws {
        let fixture = try makeLosslessFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.seconds)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 1.0, end: 2.0)
        state.fades.crossfadeEnabled = true
        state.fades.crossfadeDuration = 0.01
        let timeline = state.timeline
        #expect(timeline.segments.count == 2)
        #expect(timeline.segments[0].leadOut == 0.01)
        #expect(timeline.segments[1].leadIn == 0.01)

        let out = try TestSupport.renderAll(timeline, source: fixture.source)
        let overlap = Int(0.01 * Double(pipelineRate))
        #expect(out[0].count == 2 * pipelineRate - overlap)
        #expect(Array(out[0].prefix(pipelineRate - overlap)) == Array(fixture.samples[0].prefix(pipelineRate - overlap)))
        for index in 0..<overlap {
            let progress = Double(index) / Double(overlap)
            let head = fixture.samples[0][pipelineRate - overlap + index]
            let tail = fixture.samples[0][2 * pipelineRate + index]
            #expect(abs(out[0][pipelineRate - overlap + index] - (head * Float(1 - progress) + tail * Float(progress))) < 1e-6)
        }
        #expect(out[0][pipelineRate] == fixture.samples[0][2 * pipelineRate + overlap])
    }

    @Test func removingWithoutCrossfadeJoinsEndToStart() throws {
        let fixture = try makeLosslessFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.seconds)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 1.0, end: 2.0)
        state.fades.crossfadeEnabled = false
        let out = try TestSupport.renderAll(state.timeline, source: fixture.source)
        #expect(out[0].count == 2 * pipelineRate)
        #expect(out[0][pipelineRate - 1] == fixture.samples[0][pipelineRate - 1])
        #expect(out[0][pipelineRate] == fixture.samples[0][2 * pipelineRate])
    }

    @Test func selectionIsKeptUsable() {
        var state = EditState(sourceDuration: 10)
        state.setSelectionStart(9.99)
        #expect(state.selection.duration >= EditState.minimumSelection - 1e-9)
        state.setSelectionEnd(0.001)
        #expect(state.selection.duration >= EditState.minimumSelection - 1e-9)
        state.setSelectionStart(-5)
        state.setSelectionEnd(50)
        #expect(state.selection == TimeRange(start: 0, end: 10))
        state.setPlayhead(20)
        #expect(state.playhead == 10)
        // Fades never overlap each other.
        state.selection = TimeRange(start: 2, end: 2.3)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 10)
        state.fades.fadeOut = Fade(isEnabled: true, duration: 10)
        #expect(state.timeline.fadeIn.duration <= 0.15)
        #expect(state.timeline.fadeOut.duration <= 0.15)
    }

    @Test func timelineMapsBetweenSourceAndOutput() {
        var state = EditState(sourceDuration: 10)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 4, end: 6)
        state.fades.crossfadeEnabled = false
        let timeline = state.timeline
        #expect(timeline.duration == 8)
        #expect(timeline.sourceTime(forOutputTime: 5) == 7)
        #expect(timeline.outputTime(forSourceTime: 5) == nil)
        #expect(timeline.outputTime(forSourceTime: 7) == 5)
        #expect(timeline.sourceTime(forOutputTime: 9) == nil)
    }

    @Test func methodIsLosslessOnlyWhenNothingNeedsEncoding() throws {
        let fixture = try makeCutterFixture(seconds: 4)
        defer { TestSupport.remove(fixture.directory) }
        let destination = fixture.directory.appendingPathComponent("out.mp3")
        var state = EditState(sourceDuration: fixture.decodedDuration)
        func method() -> ExportOutcome.Method { ExportEngine.method(for: ExportRequest(source: fixture.url, mp3: fixture.mp3, state: state, destinations: [destination])) }

        state.selection = TimeRange(start: 1, end: 3)
        #expect(method() == .lossless)
        state.fades.fadeIn.isEnabled = true
        #expect(method() == .reencoded)
        state.fades.fadeIn.isEnabled = false
        state.mode = .removeSelection
        state.fades.crossfadeEnabled = true
        #expect(method() == .reencoded)
        state.fades.crossfadeEnabled = false
        #expect(method() == .lossless)
        #expect(ExportEngine.method(for: ExportRequest(source: fixture.url, mp3: fixture.mp3, state: state, operation: .split(at: 2), destinations: [destination, destination])) == .lossless)
        #expect(ExportEngine.method(for: ExportRequest(source: fixture.url, mp3: nil, state: state, destinations: [destination])) == .reencoded)
    }

    @Test func removingTheWholeFileIsRefused() throws {
        let fixture = try makeCutterFixture(seconds: 4)
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.decodedDuration)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 0, end: state.sourceDuration)

        #expect(throws: CutterError.self) {
            try exportFixture(fixture, to: "empty.mp3", state: state)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("empty.mp3").path))
    }

    @Test func reencodeAppliesFades() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.decodedDuration)
        state.selection = TimeRange(start: 1.0, end: 4.0)
        state.fades.fadeIn = Fade(isEnabled: true, duration: 0.5)
        state.fades.fadeOut = Fade(isEnabled: true, duration: 1.0)
        let (outcome, url) = try exportFixture(fixture, to: "faded.mp3", state: state)
        #expect(outcome.method == .reencoded)

        let decoded = try TestSupport.decode(url)[0]
        let pipelineRate = Double(fixture.sampleRate)
        #expect(abs(Double(decoded.count) / pipelineRate - 3.0) < 0.05)
        let opening = TestSupport.rms(decoded, from: 0, count: Int(0.05 * pipelineRate))
        let middle = TestSupport.rms(decoded, from: Int(1.2 * pipelineRate), count: Int(0.2 * pipelineRate))
        let closing = TestSupport.rms(decoded, from: decoded.count - Int(0.05 * pipelineRate), count: Int(0.05 * pipelineRate))
        #expect(middle > 0.05)
        #expect(opening < middle * 0.25)
        #expect(closing < middle * 0.25)

        // LAME's own header survives, so the file is gapless too.
        let stream = try MP3StreamIndex.scan(try Data(contentsOf: url))
        #expect(stream.vbrHeader?.encoderDelay == LameEncoder.encoderDelay)
        #expect(stream.vbrHeader?.encoderPadding ?? -1 > 0)
    }

    @Test func reencodeJoinsWithCrossfade() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        var state = EditState(sourceDuration: fixture.decodedDuration)
        state.mode = .removeSelection
        state.selection = TimeRange(start: 2.0, end: 3.5)
        state.fades.crossfadeEnabled = true
        state.fades.crossfadeDuration = 0.01
        let (outcome, url) = try exportFixture(fixture, to: "joined.mp3", state: state)
        #expect(outcome.method == .reencoded)
        #expect(outcome.notes.isEmpty)
        let decoded = try TestSupport.decode(url)[0]
        #expect(abs(Double(decoded.count) / Double(fixture.sampleRate) - 4.49) < 0.05)
    }
}

private let pipelineRate = 32000

struct LosslessFixture {
    let directory: URL
    let url: URL
    let samples: [[Float]]
    let source: AudioSource
    var seconds: Double { Double(samples[0].count) / Double(pipelineRate) }
}

func makeLosslessFixture(seconds: Double = 3) throws -> LosslessFixture {
    let directory = try TestSupport.makeDirectory()
    let frames = Int(seconds * Double(pipelineRate))
    let samples = TestSupport.signal(frames: frames, channels: 2)
    let url = directory.appendingPathComponent("source.caf")
    try TestSupport.writeLossless(samples, sampleRate: pipelineRate, to: url)
    let source = try AudioSource(url: url)
    return LosslessFixture(directory: directory, url: url, samples: samples, source: source)
}
