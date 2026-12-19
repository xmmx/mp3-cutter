import Accelerate
import AVFoundation
import Foundation

/// Renders an `OutputTimeline` as PCM: reads the source, applies fade and
/// crossfade gains, and mixes overlapping segments.
public enum PcmProcessor {
    public static let defaultChunkFrames = 1 << 15

    /// Streams output frames `[from, to)` in chunks to `sink`. `to` defaults to
    /// the end of the timeline.
    public static func stream(
        timeline: OutputTimeline,
        source: AudioSource,
        from start: Int64 = 0,
        to end: Int64? = nil,
        chunkFrames: Int = defaultChunkFrames,
        shouldCancel: () -> Bool = { false },
        _ sink: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        let total = min(end ?? Int64.max, frameLimit(timeline, source: source))
        guard start >= 0, start < total else { return }
        guard let output = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(chunkFrames)),
              let scratch = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(chunkFrames)) else {
            throw CutterError.cannotOpen("не удалось выделить буфер")
        }

        let sampleRate = source.sampleRate
        let channelCount = source.channelCount
        var gains = [Float](repeating: 1, count: chunkFrames)
        let spans = timeline.segments.map { segment in
            (output: frame(segment.outputStart, sampleRate)..<frame(segment.outputEnd, sampleRate),
             source: frame(segment.source.start, sampleRate),
             segment: segment)
        }

        var position = start
        while position < total {
            if shouldCancel() { throw CutterError.cancelled }
            let count = Int(min(Int64(chunkFrames), total - position))
            output.frameLength = AVAudioFrameCount(count)
            for channel in 0..<channelCount {
                output.floatChannelData![channel].update(repeating: 0, count: count)
            }

            for span in spans {
                let from = max(position, span.output.lowerBound)
                let to = min(position + Int64(count), span.output.upperBound)
                guard from < to else { continue }
                let read = try source.read(from: span.source + (from - span.output.lowerBound), count: Int(to - from), into: scratch)
                guard read > 0 else { continue }

                var isUnity = true
                for index in 0..<read {
                    let time = Double(from + Int64(index)) / sampleRate
                    let gain = timeline.fadeGain(at: time) * span.segment.mixGain(at: time)
                    gains[index] = Float(gain)
                    if gain != 1 { isUnity = false }
                }
                let offset = Int(from - position)
                for channel in 0..<channelCount {
                    let input = scratch.floatChannelData![channel]
                    let target = output.floatChannelData![channel] + offset
                    if isUnity {
                        vDSP_vadd(target, 1, input, 1, target, 1, vDSP_Length(read))
                    } else {
                        vDSP_vma(input, 1, gains, 1, target, 1, target, 1, vDSP_Length(read))
                    }
                }
            }
            try sink(output)
            position += Int64(count)
        }
    }

    /// Renders frames `[from, to)` into a single buffer.
    public static func render(
        timeline: OutputTimeline,
        source: AudioSource,
        from start: Int64,
        to end: Int64
    ) throws -> AVAudioPCMBuffer? {
        let total = min(end, frameLimit(timeline, source: source))
        guard total > start else { return nil }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: AVAudioFrameCount(total - start)) else {
            throw CutterError.cannotOpen("не удалось выделить буфер")
        }
        try stream(timeline: timeline, source: source, from: start, to: total, chunkFrames: Int(total - start)) { chunk in
            let offset = Int(buffer.frameLength)
            for channel in 0..<buffer.format.channelCount {
                (buffer.floatChannelData![Int(channel)] + offset).update(
                    from: chunk.floatChannelData![Int(channel)],
                    count: Int(chunk.frameLength)
                )
            }
            buffer.frameLength += chunk.frameLength
        }
        return buffer
    }

    /// The last frame the timeline can actually deliver from the source.
    static func frameLimit(_ timeline: OutputTimeline, source: AudioSource) -> Int64 {
        let nominal = frame(timeline.duration, source.sampleRate)
        guard let last = timeline.segments.last else { return 0 }
        let available = source.reportedFrameCount - frame(last.source.start, source.sampleRate)
        return min(nominal, frame(last.outputStart, source.sampleRate) + max(0, available))
    }

    static func frame(_ time: TimeInterval, _ sampleRate: Double) -> Int64 {
        Int64((time * sampleRate).rounded())
    }
}
