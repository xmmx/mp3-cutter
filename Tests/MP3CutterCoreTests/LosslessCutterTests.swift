import Foundation
import Testing
@testable import MP3CutterCore

/// Largest difference between two sample arrays, over their common length.
func worstDifference(_ a: [Float], _ b: [Float]) -> Float {
    zip(a, b).reduce(0) { max($0, abs($1.0 - $1.1)) }
}

/// A LAME-encoded file with the given layout, decoded by Apple's decoder.
func makeLayoutFixture(rate: Int, channels: Int, seconds: Int = 4, quality: MP3Quality = .vbr(0)) throws
    -> (url: URL, index: MP3StreamIndex, samples: [[Float]]) {
    let directory = try TestSupport.makeDirectory()
    let samples = TestSupport.signal(frames: rate * seconds, channels: channels)
    let bytes = try TestSupport.encode(samples, sampleRate: rate, quality: quality)
    let url = try TestSupport.write(bytes, name: "source.mp3", in: directory)
    let index = try MP3StreamIndex.scan(Data(bytes))
    return (url, index, try TestSupport.decode(url))
}

@Suite struct LosslessCutterTests {
    @Test(arguments: [44100, 48000, 22050])
    func trimIsSampleExact(sampleRate: Int) throws {
        let fixture = try makeCutterFixture(rate: sampleRate)
        defer { TestSupport.remove(fixture.directory) }
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        // Neither end falls on a frame boundary.
        edit.selection = TimeRange(start: 1.5001, end: 4.0137)
        let (outcome, url) = try exportFixture(fixture, to: "trim.mp3", state: edit)
        #expect(outcome.method == .lossless)
        #expect(outcome.notes.isEmpty)
        let start = Int((1.5001 * Double(sampleRate)).rounded())
        let end = Int((4.0137 * Double(sampleRate)).rounded())

        let decoded = try TestSupport.decode(url)[0]
        #expect(decoded.count == end - start)
        #expect(worstDifference(decoded, Array(fixture.apple[0][start..<end])) < 0.001)

        guard FileManager.default.fileExists(atPath: ffmpegPath.path) else { return }
        let reference = try decodeLeftChannelWithFFmpeg(fixture.url)
        let decodedByFFmpeg = try decodeLeftChannelWithFFmpeg(url)
        #expect(decodedByFFmpeg.count == end - start)
        #expect(worstDifference(decodedByFFmpeg, Array(reference[start..<end])) < 0.001)
    }

    @Test(arguments: [MP3Quality.vbr(0), .cbr(128), .cbr(320), .vbr(4)])
    func xingHeaderDescribesTheResult(quality: MP3Quality) throws {
        let fixture = try makeCutterFixture(quality: quality)
        defer { TestSupport.remove(fixture.directory) }
        let start = fixture.mp3.frameContaining(1.5)
        let end = fixture.mp3.frameEnd(atDecodedTime: 4.0)
        // The stream runs on past the cut by at least the decoder latency.
        #expect(end.frame > start.frame)
        #expect(end.padding >= MP3StreamIndex.decoderDelay)
        #expect(end.padding < fixture.spf + MP3StreamIndex.decoderDelay)
        let preRoll = LosslessCutter.preRoll(before: start.frame, leadingSkip: start.skip, index: fixture.index)
        // Two frames of pre-roll whenever the delay budget allows it, never more than the tag can declare.
        #expect(preRoll == min(2, start.frame) || start.skip + 2 * fixture.spf > LosslessCutter.maxEncoderDelay)
        #expect(preRoll * fixture.spf + start.skip <= LosslessCutter.maxEncoderDelay)
        let result = try LosslessCutter.render(
            index: fixture.index, keeping: [start.frame..<end.frame], leadingSkip: start.skip, encoderPadding: end.padding
        ) { try HeaderTemplateFactory.make(for: fixture.index) }

        let rescanned = try MP3StreamIndex.scan(result.data)
        // The pre-roll frames are physically in the file and declared as delay.
        #expect(result.frameCount == end.frame - start.frame + preRoll)
        #expect(rescanned.frameCount == result.frameCount)
        #expect(rescanned.vbrHeader?.encoderDelay == preRoll * fixture.spf + start.skip)
        #expect(rescanned.vbrHeader?.encoderPadding == end.padding)
        #expect(rescanned.vbrHeader?.frames == result.frameCount)
        #expect(rescanned.vbrHeader?.bytes == result.data.count - fixture.index.id3v2Length)
        #expect(rescanned.isConstantBitrate == fixture.index.isConstantBitrate)
        if let toc = rescanned.vbrHeader?.toc {
            #expect(toc[0] == 0)
            #expect(toc == toc.sorted())
        }
    }

    @Test func keepingTheBeginningPreservesOriginalDelay() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        edit.selection = TimeRange(start: 0, end: 3.0)
        let (_, url) = try exportFixture(fixture, to: "head.mp3", state: edit)
        let rescanned = try MP3StreamIndex.scan(try Data(contentsOf: url))
        #expect(rescanned.vbrHeader?.encoderDelay == fixture.index.vbrHeader?.encoderDelay)
        let decoded = try TestSupport.decode(url)[0]
        #expect(decoded.count == Int(3.0 * Double(fixture.sampleRate)))
        #expect(worstDifference(decoded, Array(fixture.apple[0].prefix(decoded.count))) < 0.001)
    }

    @Test(arguments: [44100, 22050])
    func keepingTheEndIsSampleExact(sampleRate: Int) throws {
        let fixture = try makeCutterFixture(rate: sampleRate)
        defer { TestSupport.remove(fixture.directory) }
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        edit.selection = TimeRange(start: 3.0011, end: fixture.decodedDuration)
        let (outcome, url) = try exportFixture(fixture, to: "tail.mp3", state: edit)
        #expect(outcome.notes.isEmpty)
        let rescanned = try MP3StreamIndex.scan(try Data(contentsOf: url))
        #expect(rescanned.vbrHeader?.encoderPadding == fixture.index.vbrHeader?.encoderPadding)
        let start = fixture.mp3.frameContaining(3.0011)
        let preRoll = LosslessCutter.preRoll(before: start.frame, leadingSkip: start.skip, index: fixture.index)
        #expect(preRoll == 2)
        #expect(rescanned.vbrHeader?.encoderDelay == preRoll * fixture.spf + start.skip)
        let decoded = try TestSupport.decode(url)[0]
        let first = Int((3.0011 * Double(sampleRate)).rounded())
        #expect(decoded.count == fixture.apple[0].count - first)
        #expect(worstDifference(decoded, Array(fixture.apple[0][first...])) < 0.001)
    }

    @Test func removingTheMiddleLosslesslyTellsAboutTheSplice() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        edit.selection = TimeRange(start: 2.0, end: 3.5)
        edit.mode = .removeSelection
        edit.fades.crossfadeEnabled = false
        let (outcome, url) = try exportFixture(fixture, to: "joined.mp3", state: edit)
        #expect(outcome.method == .lossless)
        #expect(outcome.notes.contains { $0.contains("кроссфейд") })

        let decoded = try TestSupport.decode(url)[0]
        let spf = fixture.spf
        let head = fixture.mp3.wholeFrames(before: 2.0)
        let tail = fixture.mp3.frameIndex(atOrAfter: 3.5)
        // Both cuts sit on frame boundaries just outside the selection.
        #expect(decoded.count == fixture.apple[0].count - (tail - head) * spf)
        // Up to a frame before the splice everything is the source.
        #expect(worstDifference(Array(decoded[0..<((head - 1) * spf)]), Array(fixture.apple[0][0..<((head - 1) * spf)])) < 0.001)
        // The splice adds no energy of its own: apart from a small transient at
        // the seam, nothing there is louder than the recording around it.
        let loudAround = ((head - 4) * spf)..<((tail + 4) * spf)
        let atSplice = ((head - 1) * spf)..<(head + 2) * spf
        #expect(atSplice.reduce(0 as Float) { max($0, abs(decoded[$1])) }
            <= loudAround.reduce(0 as Float) { max($0, abs(fixture.apple[0][$1])) } * 1.1 + 0.001)
        // From the frame after the silenced one on, the tail is the source again.
        let from = (head + 2) * spf
        let tailFrom = (tail + 2) * spf
        #expect(worstDifference(Array(decoded[from...]), Array(fixture.apple[0][tailFrom..<tailFrom + decoded.count - from])) < 0.001)
    }

    @Test func spliceKeepsTheTailExactWithFFmpeg() throws {
        guard FileManager.default.fileExists(atPath: ffmpegPath.path) else { return }
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        let reference = try decodeLeftChannelWithFFmpeg(fixture.url)
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        edit.selection = TimeRange(start: 2.0, end: 3.5)
        edit.mode = .removeSelection
        edit.fades.crossfadeEnabled = false
        let (outcome, url) = try exportFixture(fixture, to: "joined.mp3", state: edit)
        #expect(outcome.notes.contains { $0.contains("стыке") })

        let decoded = try decodeLeftChannelWithFFmpeg(url)
        let spf = fixture.spf
        let head = fixture.mp3.wholeFrames(before: 2.0)
        let tail = fixture.mp3.frameIndex(atOrAfter: 3.5)
        let from = (head + 2) * spf
        let tailFrom = (tail + 2) * spf
        #expect(decoded.count == reference.count - (tail - head) * spf)
        #expect(worstDifference(Array(decoded[from...]), Array(reference[tailFrom..<tailFrom + decoded.count - from])) < 0.001)
    }

    @Test(arguments: [(44100, 2), (44100, 1), (22050, 2), (22050, 1), (48000, 2), (32000, 1)])
    func silencedFramesDecodeToSilenceAndFeedTheNext(rate: Int, channels: Int) throws {
        let fixture = try makeLayoutFixture(rate: rate, channels: channels)
        defer { TestSupport.remove(fixture.url.deletingLastPathComponent()) }
        let index = fixture.index
        let spf = index.samplesPerFrame
        let head = 20
        let tail = 40
        // The frames that cannot draw on enough payload before them get silenced.
        var silenced = [Int]()
        var available = 0
        for frame in tail..<tail + 6 where available <= FrameSilencer.maximumDependency(isMPEG1: index.header.isMPEG1) {
            if available >= Int(index.mainDataBegin[frame]) { break }
            silenced.append(frame)
            available += index.payloadLength(of: frame)
        }
        #expect(!silenced.isEmpty)

        let result = try LosslessCutter.render(
            index: index, keeping: [0..<head, tail..<index.frameCount], encoderPadding: index.vbrHeader?.encoderPadding ?? 0
        ) { try HeaderTemplateFactory.make(for: index) }
        #expect(result.frameCount == head + index.frameCount - tail)
        #expect(result.encoderDelay == index.vbrHeader?.encoderDelay)
        #expect(result.silencedFrameCount == silenced.count)
        #expect(result.warnings == [.silenceAtSplice(milliseconds: Int((Double(silenced.count) * Double(spf) / Double(rate) * 1000).rounded()))])

        // Silenced frames keep their length; the first claims no history, each
        // later one no more than the frames before it carry.
        let rescanned = try MP3StreamIndex.scan(result.data)
        #expect(rescanned.frameCount == result.frameCount)
        #expect(Array(rescanned.lengths[head...]) == Array(index.lengths[tail...]))
        var history = 0
        for (position, frame) in silenced.enumerated() {
            let mainDataBegin = Int(rescanned.mainDataBegin[head + position])
            #expect(mainDataBegin <= history)
            if position == 0 { #expect(mainDataBegin == 0) }
            history += index.payloadLength(of: frame)
        }

        let directory = fixture.url.deletingLastPathComponent()
        let url = try TestSupport.write(Array(result.data), name: "spliced.mp3", in: directory)
        let output = try TestSupport.decode(url)[0]
        #expect(output.count == fixture.samples[0].count - (tail - head) * spf)
        // The silenced frames leave a dip: nothing new is added around them,
        // and the level over the stretch is clearly below the source's.
        let around = (head * spf - spf)..<(head * spf + silenced.count * spf + spf)
        let sourceAround = around.map { $0 - head * spf + tail * spf }
        let loudest = zip(around, sourceAround).reduce(0 as Float) { max($0, abs(output[$1.0])) }
        let sourceLoudest = sourceAround.reduce(0 as Float) { max($0, abs(fixture.samples[0][$1])) }
        #expect(loudest <= sourceLoudest * 1.1 + 0.001)
        func level<S: Sequence>(_ samples: [Float], _ indices: S) -> Float where S.Element == Int {
            var sum: Double = 0
            var count: Double = 0
            for index in indices {
                sum += Double(samples[index] * samples[index])
                count += 1
            }
            return Float((sum / count).squareRoot())
        }
        #expect(level(output, around) < level(fixture.samples[0], sourceAround) * 0.92)
        // Once the overlap is past, the audio is the source bit for bit.
        let from = (head + silenced.count + 1) * spf
        let sourceFrom = (tail + silenced.count + 1) * spf
        #expect(worstDifference(Array(output[from...]), Array(fixture.samples[0][sourceFrom..<sourceFrom + output.count - from])) < 0.001)

        guard FileManager.default.fileExists(atPath: ffmpegPath.path) else { return }
        let reference = try decodeLeftChannelWithFFmpeg(fixture.url)
        let decoded = try decodeLeftChannelWithFFmpeg(url)
        #expect(decoded.count == reference.count - (tail - head) * spf)
        #expect(worstDifference(Array(decoded[from...]), Array(reference[sourceFrom..<sourceFrom + decoded.count - from])) < 0.001)
    }

    @Test(arguments: [44100, 48000, 22050])
    func splitGivesTwoSampleExactParts(sampleRate: Int) throws {
        let fixture = try makeCutterFixture(rate: sampleRate)
        defer { TestSupport.remove(fixture.directory) }
        let headURL = fixture.directory.appendingPathComponent("part1.mp3")
        let tailURL = fixture.directory.appendingPathComponent("part2.mp3")
        _ = try ExportEngine.perform(
            ExportRequest(source: fixture.url, mp3: fixture.mp3, state: EditState(sourceDuration: fixture.decodedDuration),
                          operation: .split(at: 3.0007), destinations: [headURL, tailURL]),
            progress: { _ in }, shouldCancel: { false }
        )
        let cut = Int((3.0007 * Double(sampleRate)).rounded())
        let head = try TestSupport.decode(headURL)[0]
        let tail = try TestSupport.decode(tailURL)[0]
        // Nothing is lost and nothing is repeated between the parts.
        #expect(head.count == cut)
        #expect(tail.count == fixture.apple[0].count - cut)
        #expect(worstDifference(head, Array(fixture.apple[0][0..<cut])) < 0.001)
        #expect(worstDifference(tail, Array(fixture.apple[0][cut...])) < 0.001)

        guard FileManager.default.fileExists(atPath: ffmpegPath.path) else { return }
        let reference = try decodeLeftChannelWithFFmpeg(fixture.url)
        let headByFFmpeg = try decodeLeftChannelWithFFmpeg(headURL)
        let tailByFFmpeg = try decodeLeftChannelWithFFmpeg(tailURL)
        #expect(headByFFmpeg.count == cut)
        #expect(worstDifference(headByFFmpeg, Array(reference[0..<cut])) < 0.001)
        #expect(tailByFFmpeg.count == reference.count - cut)
        #expect(worstDifference(tailByFFmpeg, Array(reference[cut...])) < 0.001)
    }

    @Test func id3TagTravelsWithTheAudio() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        // A minimal ID3v2 tag: header plus ten bytes of padding.
        let tag: [UInt8] = Array("ID3".utf8) + [3, 0, 0, 0, 0, 0, 10] + [UInt8](repeating: 0, count: 10)
        let tagged = tag + Array(try Data(contentsOf: fixture.url))
        let url = try TestSupport.write(tagged, name: "tagged.mp3", in: fixture.directory)
        let index = try MP3StreamIndex.scan(Data(tagged))
        #expect(index.id3v2Length == 20)
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        edit.selection = TimeRange(start: 1.0, end: 2.0)
        let output = fixture.directory.appendingPathComponent("out.mp3")
        _ = try ExportEngine.perform(
            ExportRequest(source: url, mp3: MP3Info(stream: index, decodedFrameCount: Int64(fixture.apple[0].count)),
                          state: edit, destinations: [output]),
            progress: { _ in }, shouldCancel: { false }
        )
        let written = try Data(contentsOf: output)
        #expect(Array(written.prefix(20)) == tag)
        #expect(try MP3StreamIndex.scan(written).vbrHeader != nil)
    }

    @Test func refusesToOverwriteTheSourceOrExistingFiles() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        let edit = EditState(sourceDuration: fixture.decodedDuration)
        #expect(throws: CutterError.self) {
            _ = try ExportEngine.perform(ExportRequest(source: fixture.url, mp3: fixture.mp3, state: edit, destinations: [fixture.url]),
                                         progress: { _ in }, shouldCancel: { false })
        }
        let existing = try TestSupport.write([1, 2, 3], name: "existing.mp3", in: fixture.directory)
        #expect(throws: CutterError.self) {
            _ = try ExportEngine.perform(ExportRequest(source: fixture.url, mp3: fixture.mp3, state: edit, destinations: [existing]),
                                         progress: { _ in }, shouldCancel: { false })
        }
        #expect(try Data(contentsOf: existing) == Data([1, 2, 3]))
    }

    @Test func startRules() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        let index = fixture.index
        let spf = fixture.spf

        // Deep inside the stream: two frames of pre-roll, none at the very beginning.
        #expect(LosslessCutter.preRoll(before: 100, leadingSkip: 0, index: index) == 2)
        #expect(LosslessCutter.preRoll(before: 1, leadingSkip: 0, index: index) == 1)

        // A start near the end of its frame leaves no budget for two frames.
        let tight = LosslessCutter.preRoll(before: 100, leadingSkip: spf - 1, index: index)
        #expect(tight * spf + spf - 1 <= LosslessCutter.maxEncoderDelay)
        #expect(tight == 1)

        // Positions map to the frame they fall in; inside the first frame the
        // skip counts from where the recording starts, after its encoder delay.
        let leadIn = Int(fixture.mp3.decoderLeadIn)
        #expect(leadIn > 0 && leadIn < spf)
        #expect(fixture.mp3.frameContaining(0) == (frame: 0, skip: 0))
        #expect(fixture.mp3.frameContaining(Double(100) / Double(fixture.sampleRate)) == (frame: 0, skip: 100))
        let inside = Double(3 * spf + 400 - leadIn) / Double(fixture.sampleRate)
        #expect(fixture.mp3.frameContaining(inside) == (frame: 3, skip: 400))
        let boundary = Double(5 * spf - leadIn) / Double(fixture.sampleRate)
        #expect(fixture.mp3.frameContaining(boundary) == (frame: 5, skip: 0))
    }

    @Test func aStartInsideTheFirstFrameKeepsTheHeadOfTheStream() throws {
        let fixture = try makeCutterFixture()
        defer { TestSupport.remove(fixture.directory) }
        var edit = EditState(sourceDuration: fixture.decodedDuration)
        edit.selection = TimeRange(start: 0.004, end: 2.0)
        let (outcome, url) = try exportFixture(fixture, to: "early.mp3", state: edit)
        #expect(outcome.notes.isEmpty)
        let decoded = try TestSupport.decode(url)[0]
        let first = Int((0.004 * Double(fixture.sampleRate)).rounded())
        #expect(decoded.count == Int(2.0 * Double(fixture.sampleRate)) - first)
        #expect(worstDifference(decoded, Array(fixture.apple[0][first..<(first + decoded.count)])) < 0.001)
    }
}
