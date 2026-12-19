import Foundation
@testable import MP3CutterCore

let ffmpegPath = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

struct CutterFixture {
    let directory: URL
    let url: URL
    let index: MP3StreamIndex
    let mp3: MP3Info
    /// The source decoded by Apple's decoder.
    let apple: [[Float]]
    let sampleRate: Int
    let spf: Int
    var decodedDuration: TimeInterval { Double(apple[0].count) / Double(sampleRate) }
}

func makeCutterFixture(rate: Int = 44100, seconds: Int = 6, quality: MP3Quality = .vbr(0)) throws -> CutterFixture {
    let directory = try TestSupport.makeDirectory()
    let samples = TestSupport.signal(frames: rate * seconds, channels: 2)
    let bytes = try TestSupport.encode(samples, sampleRate: rate, quality: quality)
    let url = try TestSupport.write(bytes, name: "source.mp3", in: directory)
    let index = try MP3StreamIndex.scan(Data(bytes))
    let apple = try TestSupport.decode(url)
    let mp3 = MP3Info(stream: index, decodedFrameCount: Int64(apple[0].count))
    return CutterFixture(directory: directory, url: url, index: index, mp3: mp3, apple: apple,
                         sampleRate: rate, spf: index.samplesPerFrame)
}

/// Decodes the left channel with ffmpeg; it honours the LAME tag on its own.
/// The output is forced to two channels so that mono files can be read the same way.
func decodeLeftChannelWithFFmpeg(_ url: URL) throws -> [Float] {
    let process = Process()
    process.executableURL = ffmpegPath
    process.arguments = ["-v", "error", "-i", url.path, "-f", "f32le", "-acodec", "pcm_f32le", "-ac", "2", "-"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let interleaved = data.withUnsafeBytes { raw in
        Array(UnsafeRawBufferPointer(start: raw.baseAddress, count: raw.count).bindMemory(to: Float.self))
    }
    return stride(from: 0, to: interleaved.count, by: 2).map { interleaved[$0] }
}

/// Largest difference between `actual` and `reference` over `frames` audio
/// frames starting at audio frame `frame` of the source. Both decoders drop
/// `leadIn` samples at the start, so the reference is indexed from
/// `frame * spf - leadIn`.
func worstSampleError(actual: [Float], reference: [Float], frame: Int, frames: Int, spf: Int, leadIn: Int64) -> Float {
    let start = frame * spf - Int(leadIn)
    let count = frames * spf
    var worst: Float = 0
    for index in 0..<count {
        let referenceIndex = start + index
        guard referenceIndex >= 0, referenceIndex < reference.count, index < actual.count else { break }
        worst = max(worst, abs(actual[index] - reference[referenceIndex]))
    }
    return worst
}

func exportFixture(_ fixture: CutterFixture, to name: String, state: EditState) throws -> (outcome: ExportOutcome, url: URL) {
    let url = fixture.directory.appendingPathComponent(name)
    let outcome = try ExportEngine.perform(
        ExportRequest(source: fixture.url, mp3: fixture.mp3, state: state, destinations: [url]),
        progress: { _ in }, shouldCancel: { false }
    )
    return (outcome, url)
}
