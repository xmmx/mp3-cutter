import AVFoundation
import Foundation
@testable import MP3CutterCore

enum TestSupport {
    /// A fresh, empty directory below the system temp folder.
    static func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mp3cutter-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func remove(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Deterministic band-limited noise with a slow chirp on top: easy to align
    /// by correlation and unlike anything an encoder would invent.
    static func signal(frames: Int, channels: Int) -> [[Float]] {
        var state: UInt64 = 0x9E3779B97F4A7C15
        var low = [Float](repeating: 0, count: channels)
        var out = [[Float]](repeating: [], count: channels)
        for channel in 0..<channels {
            out[channel].reserveCapacity(frames)
        }
        for frame in 0..<frames {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let white = Float(Int64(bitPattern: state >> 11)) / Float(Int64.max)
            for channel in 0..<channels {
                // One-pole lowpass keeps the signal well inside the MP3 band.
                low[channel] += 0.25 * (white - low[channel])
                let chirp = 0.35 * sin(2 * Double.pi * (220 + Double(frame) / 60) * Double(frame) / 44100)
                out[channel].append(channel == 0 ? low[channel] * 0.6 + Float(chirp) : low[channel] * 0.6)
            }
        }
        return out
    }

    static func silence(frames: Int, channels: Int) -> [[Float]] {
        [[Float]](repeating: [Float](repeating: 0, count: frames), count: channels)
    }

    /// Encodes planar samples to MP3 bytes in chunks, like the exporter does.
    static func encode(_ samples: [[Float]], sampleRate: Int, quality: MP3Quality) throws -> [UInt8] {
        let encoder = try LameEncoder(sampleRate: sampleRate, channels: samples.count, quality: quality)
        var output = [UInt8]()
        let chunk = 1 << 13
        let frames = samples[0].count
        var position = 0
        try samples[0].withUnsafeBufferPointer { left in
            var rightStorage = samples.count > 1 ? samples[1] : []
            try rightStorage.withUnsafeBufferPointer { right in
                while position < frames {
                    let count = min(chunk, frames - position)
                    let bytes = try encoder.encode(
                        left: left.baseAddress! + position,
                        right: samples.count > 1 ? right.baseAddress! + position : nil,
                        frames: count
                    )
                    output += bytes
                    position += count
                }
            }
        }
        output += try encoder.flush()
        // LAME writes a blank frame first; the real header arrives separately.
        let header = try encoder.headerFrame()
        output.replaceSubrange(0..<header.count, with: header)
        return output
    }

    static func write(_ bytes: [UInt8], name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(bytes).write(to: url, options: .atomic)
        return url
    }

    /// Decodes a file to planar Float32 with AVAudioFile.
    static func decode(_ url: URL) throws -> [[Float]] {
        let source = try AudioSource(url: url)
        var out = [[Float]](repeating: [], count: source.channelCount)
        try source.forEachChunk { buffer in
            for channel in 0..<source.channelCount {
                out[channel].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength)))
            }
        }
        return out
    }

    /// Writes lossless Float32 audio that `AudioSource` reads back bit-exactly.
    static func writeLossless(_ samples: [[Float]], sampleRate: Int, to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(samples.count))!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples[0].count))!
        for channel in 0..<samples.count {
            buffer.floatChannelData![channel].update(from: samples[channel], count: samples[channel].count)
        }
        buffer.frameLength = AVAudioFrameCount(samples[0].count)
        try file.write(from: buffer)
    }

    /// Renders a whole timeline to planar arrays.
    static func renderAll(_ timeline: OutputTimeline, source: AudioSource) throws -> [[Float]] {
        var out = [[Float]](repeating: [], count: source.channelCount)
        try PcmProcessor.stream(timeline: timeline, source: source) { chunk in
            for channel in 0..<source.channelCount {
                out[channel].append(contentsOf: UnsafeBufferPointer(start: chunk.floatChannelData![channel], count: Int(chunk.frameLength)))
            }
        }
        return out
    }

    /// Offset `o` for which `probe[k]` best matches `reference[k + o]`, searched
    /// over `range`, measured on `probe` starting at `skip` frames.
    /// Coarse-to-fine so it stays quick in debug builds.
    static func bestAlignment(probe: [Float], reference: [Float], range: ClosedRange<Int>, skip: Int = 3000) -> (offset: Int, error: Float)? {
        guard probe.count - skip > 4000 else { return nil }
        var coarse: (offset: Int, error: Float)?
        var offset = range.lowerBound
        while offset <= range.upperBound {
            if let error = alignmentError(probe: probe, reference: reference, offset: offset, skip: skip, window: 4000, step: 4),
               coarse == nil || error < coarse!.error {
                coarse = (offset, error)
            }
            offset += 8
        }
        guard let candidate = coarse else { return nil }
        var best = candidate
        for fine in max(range.lowerBound, candidate.offset - 8)...min(range.upperBound, candidate.offset + 8) {
            if let error = alignmentError(probe: probe, reference: reference, offset: fine, skip: skip, window: 12000, step: 1),
               error < best.error {
                best = (fine, error)
            }
        }
        return best
    }

    private static func alignmentError(probe: [Float], reference: [Float], offset: Int, skip: Int, window: Int, step: Int) -> Float? {
        let start = skip + offset
        guard start >= 0 else { return nil }
        var sum: Double = 0
        var count = 0
        var index = 0
        while index < window {
            let referenceIndex = start + index
            guard referenceIndex < reference.count, skip + index < probe.count else { break }
            let diff = Double(probe[skip + index] - reference[referenceIndex])
            sum += diff * diff
            count += 1
            index += step
        }
        guard count > 0 else { return nil }
        return Float((sum / Double(count)).squareRoot())
    }

    /// Root mean square of a stretch of samples.
    static func rms(_ samples: [Float], from: Int, count: Int) -> Float {
        guard from >= 0, from < samples.count else { return 0 }
        let end = min(from + count, samples.count)
        var sum: Double = 0
        for index in from..<end {
            let value = Double(samples[index])
            sum += value * value
        }
        return Float((sum / Double(end - from)).squareRoot())
    }
}
