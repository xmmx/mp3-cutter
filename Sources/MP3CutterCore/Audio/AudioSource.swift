import AVFoundation
import Foundation

/// Reads decoded PCM of an audio file as planar Float32.
/// Not thread-safe: use one instance per task.
public final class AudioSource {
    public let url: URL
    public let file: AVAudioFile
    public let format: AVAudioFormat

    public var sampleRate: Double { format.sampleRate }
    public var channelCount: Int { Int(format.channelCount) }

    public init(url: URL) throws {
        self.url = url
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw CutterError.cannotOpen(error.localizedDescription)
        }
        format = file.processingFormat
    }

    /// Number of frames reported by the container; for MP3 this is an estimate
    /// until the file has been read to the end.
    public var reportedFrameCount: Int64 { Int64(file.length) }

    /// Reads up to `count` frames starting at `start` into `buffer`, which must
    /// have capacity for `count` frames. Returns the number of frames read.
    @discardableResult
    public func read(from start: Int64, count: Int, into buffer: AVAudioPCMBuffer) throws -> Int {
        precondition(Int(buffer.frameCapacity) >= count, "buffer too small")
        buffer.frameLength = 0
        guard start >= 0, start < Int64(file.length), count > 0 else { return 0 }
        file.framePosition = AVAudioFramePosition(start)
        let frames = AVAudioFrameCount(min(Int64(count), Int64(file.length) - start))
        try file.read(into: buffer, frameCount: frames)
        return Int(buffer.frameLength)
    }

    /// Decodes the whole file in chunks on the calling thread.
    /// - Parameters:
    ///   - body: called once per chunk with `buffer.frameLength` frames.
    ///   - Returns: the number of frames read in total.
    @discardableResult
    public func forEachChunk(
        chunkFrames: Int = 1 << 16,
        shouldCancel: () -> Bool = { false },
        _ body: (AVAudioPCMBuffer) throws -> Void
    ) throws -> Int64 {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames))
        guard let buffer else {
            throw CutterError.cannotOpen("не удалось выделить буфер")
        }
        var read: Int64 = 0
        while true {
            if shouldCancel() { throw CutterError.cancelled }
            buffer.frameLength = 0
            let frames = AVAudioFrameCount(min(Int64(chunkFrames), Int64(file.length) - file.framePosition))
            guard frames > 0 else { break }
            try file.read(into: buffer, frameCount: frames)
            if buffer.frameLength == 0 { break }
            try body(buffer)
            read += Int64(buffer.frameLength)
        }
        return read
    }
}
