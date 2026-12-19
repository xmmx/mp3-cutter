import AVFoundation
import Foundation

/// Everything the editor needs to know about an opened MP3 stream.
public struct MP3Info: Sendable {
    public let stream: MP3StreamIndex
    /// Bitrate when every frame has the same one.
    public let constantBitrateKbps: Int?
    public let averageBitrateKbps: Int
    /// Decoded frames that precede the first audio frame's sample 0: the
    /// encoder delay that gapless-aware decoders trim from the start.
    public let decoderLeadIn: Int64

    init(stream: MP3StreamIndex, decodedFrameCount: Int64) {
        self.stream = stream
        constantBitrateKbps = stream.isConstantBitrate ? Int(stream.bitrates[0]) : nil
        let seconds = Double(stream.totalSamples) / Double(stream.sampleRate)
        averageBitrateKbps = seconds > 0 ? Int((Double(stream.audioByteCount) * 8 / seconds / 1000).rounded()) : 0
        decoderLeadIn = Self.leadIn(of: stream, decodedFrameCount: decodedFrameCount)
    }

    /// Figures out from the decoded length how much the decoder trimmed.
    /// Gapless decoders drop `encoderDelay` samples at the start and
    /// `encoderPadding` at the end, so decoded frame 0 is stream sample
    /// `encoderDelay`.
    private static func leadIn(of stream: MP3StreamIndex, decodedFrameCount: Int64) -> Int64 {
        let missing = stream.totalSamples - decodedFrameCount
        let delay = stream.vbrHeader?.encoderDelay.map(Int64.init)
        let padding = stream.vbrHeader?.encoderPadding.map(Int64.init)
        let candidates: [(leadIn: Int64, tail: Int64)] = [
            (delay ?? 0, padding ?? 0),
            (delay ?? 0, 0),
            (0, padding ?? 0),
            (0, 0),
        ]
        return candidates.first { $0.leadIn + $0.tail == missing }?.leadIn ?? 0
    }

    /// The audio frame a decoded-time position falls in, and how many samples
    /// before it a stream starting with that frame has to hide. Inside the
    /// first frame they are counted from where the recording itself starts,
    /// since the stream then keeps its original encoder delay.
    public func frameContaining(_ time: TimeInterval) -> (frame: Int, skip: Int) {
        let requested = Int64((max(time, 0) * Double(stream.sampleRate)).rounded())
        let sample = min(requested + decoderLeadIn, stream.totalSamples)
        let frame = min(stream.frameCount, Int(sample / Int64(stream.samplesPerFrame)))
        let skip = frame == 0 ? Int(min(requested, sample)) : Int(sample) - frame * stream.samplesPerFrame
        return (frame, skip)
    }

    /// First audio frame that starts at or after a decoded-time position.
    public func frameIndex(atOrAfter time: TimeInterval) -> Int {
        guard time > 0 else { return 0 }
        let sample = time * Double(stream.sampleRate) + Double(decoderLeadIn)
        return min(stream.frameCount, Int((sample / Double(stream.samplesPerFrame)).rounded(.up)))
    }

    /// Number of whole audio frames that start before a decoded-time position.
    public func wholeFrames(before time: TimeInterval) -> Int {
        guard time > 0 else { return 0 }
        let sample = time * Double(stream.sampleRate) + Double(decoderLeadIn)
        return min(stream.frameCount, max(0, Int((sample / Double(stream.samplesPerFrame)).rounded(.down))))
    }

    /// Where a piece that stops at decoded time `time` may end.
    ///
    /// A decoder releases the audio it has read only after its own latency of
    /// 529 samples, so the stream has to carry at least that much audio beyond
    /// the cut. The extra audio is declared as encoder padding and is skipped
    /// by gapless players. When `time` is the end of the recording, the
    /// padding of the source is kept.
    public func frameEnd(atDecodedTime time: TimeInterval) -> (frame: Int, padding: Int) {
        let spf = Int64(stream.samplesPerFrame)
        let total = stream.totalSamples
        let sourcePadding = stream.vbrHeader?.encoderPadding ?? 0
        let requested = Int64((time * Double(stream.sampleRate)).rounded()) + decoderLeadIn
        if requested >= total {
            return (stream.frameCount, sourcePadding)
        }
        let required = requested + Int64(MP3StreamIndex.decoderDelay)
        let frame = min(stream.frameCount, Int((required + spf - 1) / spf))
        let padding = frame == stream.frameCount ? sourcePadding : Int(Int64(frame) * spf - requested)
        return (frame, padding)
    }

    /// A quality preset sized like the source, for the "same as source" option.
    public var sourceMatchingQuality: MP3Quality {
        if let constantBitrateKbps {
            return .cbr(constantBitrateKbps)
        }
        let rate = min(max(averageBitrateKbps, 8), MP3Quality.maxBitrate(forSampleRate: stream.sampleRate))
        return .abr(rate)
    }

    public var bitrateLabel: String {
        constantBitrateKbps.map { "\($0) kbps" } ?? "~\(averageBitrateKbps) kbps VBR"
    }
}

/// An opened audio file with its waveform.
public struct SourceDocument: Sendable {
    public let url: URL
    public let fileName: String
    public let sampleRate: Double
    public let channelCount: Int
    public let decodedFrameCount: Int64
    public let peaks: WaveformPeaks
    /// Present when the file is an MP3 that can be cut without re-encoding.
    public let mp3: MP3Info?

    public var duration: TimeInterval { Double(decodedFrameCount) / sampleRate }
    public var canCutLosslessly: Bool { mp3 != nil }

    public var summary: String {
        var parts = [String]()
        if let mp3 {
            parts.append(mp3.bitrateLabel)
        }
        let kilohertz = sampleRate / 1000
        parts.append(kilohertz == kilohertz.rounded() ? "\(Int(kilohertz)) кГц" : String(format: "%.1f кГц", kilohertz))
        parts.append(channelCount == 1 ? "моно" : "стерео")
        return parts.joined(separator: " · ")
    }
}

public enum DocumentLoader {
    /// Sample rates MP3 is defined for.
    public static let mp3SampleRates: Set<Int> = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]

    /// Decodes the file and builds its waveform off the main thread.
    public static func load(
        url: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> SourceDocument {
        let task = Task.detached(priority: .userInitiated) { () throws -> SourceDocument in
            let source = try AudioSource(url: url)
            let rate = Int(source.sampleRate)
            guard mp3SampleRates.contains(rate) else {
                throw CutterError.unsupportedFormat("частота дискретизации \(rate) Гц не поддерживается MP3")
            }
            guard (1...2).contains(source.channelCount) else {
                throw CutterError.unsupportedFormat("\(source.channelCount) каналов")
            }

            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let peaks = try WaveformPeaks.build(from: source) { value in
                progress(0.1 + 0.9 * value)
            }
            progress(1)

            // Only trust the frame index when it agrees with what was decoded.
            var mp3: MP3Info?
            if let stream = try? MP3StreamIndex.scan(data) {
                let streamDuration = Double(stream.totalSamples) / Double(stream.sampleRate)
                if abs(streamDuration - Double(peaks.frameCount) / source.sampleRate) < 0.5 {
                    mp3 = MP3Info(stream: stream, decodedFrameCount: peaks.frameCount)
                }
            }

            return SourceDocument(
                url: url,
                fileName: url.lastPathComponent,
                sampleRate: source.sampleRate,
                channelCount: source.channelCount,
                decodedFrameCount: peaks.frameCount,
                peaks: peaks,
                mp3: mp3
            )
        }
        return try await task.value
    }
}
