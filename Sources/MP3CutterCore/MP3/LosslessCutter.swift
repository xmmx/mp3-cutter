import Foundation

/// Assembles a new MP3 stream out of whole frames of an existing one, without
/// re-encoding.
///
/// An MP3 frame is not self-contained: it usually starts reading its data in
/// bytes that earlier frames stored for it (the bit reservoir). The cutter
/// deals with that in two ways:
///
/// - Where a new stream *starts*, a frame or two before the first audible one
///   come along as hidden pre-roll and are declared as encoder delay in the
///   LAME tag, so gapless players skip them. The delay also covers part of the
///   first audible frame, which makes the start sample-accurate.
/// - Frames that would still read bytes nobody stored — at a splice inside the
///   stream, or at a start without room for pre-roll — are *silenced* (see
///   `FrameSilencer`): they decode to silence, and every frame after them
///   bit-exactly. The listener hears a dip of a few frames instead of a burst
///   of noise.
public enum LosslessCutter {
    public enum Warning: Equatable, Sendable {
        /// The result begins with silence: there was no room for enough pre-roll.
        case silenceAtStart(milliseconds: Int)
        /// Sound drops out for a moment where two pieces meet.
        case silenceAtSplice(milliseconds: Int)
    }

    public struct Result: Sendable {
        public let data: Data
        /// Audio frames written, hidden pre-roll included.
        public let frameCount: Int
        /// Samples at the start of the stream that gapless players skip.
        public let encoderDelay: Int
        /// Frames rewritten so that they decode to silence.
        public let silencedFrameCount: Int
        public let warnings: [Warning]
    }

    /// Readers of the LAME tag discard encoder delays above 3000 samples (LAME's
    /// own `GetVbrTag` does).
    static let maxEncoderDelay = 3000

    /// - Parameters:
    ///   - pieces: audio frame ranges to keep, in order. The lower bound of the
    ///     first range is the first audible frame.
    ///   - leadingSkip: samples at the start of the first audible frame that are
    ///     not part of the result, because the start falls inside that frame.
    ///     Inside the first frame of the source they count from where the
    ///     recording itself starts, since the stream then keeps its original
    ///     encoder delay.
    ///   - encoderPadding: samples at the end of the stream that gapless players skip.
    ///   - makeHeader: produces a Xing/Info frame template for streams without a usable one.
    public static func render(
        index: MP3StreamIndex,
        keeping pieces: [Range<Int>],
        leadingSkip: Int = 0,
        encoderPadding: Int,
        makeHeader: () throws -> [UInt8]
    ) throws -> Result {
        precondition((0..<index.samplesPerFrame).contains(leadingSkip))
        let spf = index.samplesPerFrame
        var encoderDelay = index.vbrHeader?.encoderDelay ?? 0
        var warnings = [Warning]()
        /// Source frame → `main_data_begin` written into its silenced copy.
        var silenced = [Int: Int]()
        var written = [Range<Int>]()
        // Payload bytes so far that the next frame may read back.
        var available = 0
        // Frame that would continue the previous piece without a gap.
        var nextContiguous = -1

        for (position, raw) in pieces.enumerated() {
            let audible = raw.clamped(to: 0...index.frameCount)
            guard !audible.isEmpty else { continue }
            var first = audible.lowerBound
            if position == 0 {
                if first == 0 {
                    // The stream keeps its own beginning, so the original delay stays.
                    encoderDelay = (index.vbrHeader?.encoderDelay ?? 0) + leadingSkip
                } else {
                    let preRoll = preRoll(before: first, leadingSkip: leadingSkip, index: index)
                    first -= preRoll
                    encoderDelay = preRoll * spf + leadingSkip
                }
            } else if first != nextContiguous {
                // A splice: the bytes before it belong to other audio.
                available = 0
            }

            // Silence the frames that read back more than the frames before them carry.
            var run = [Int]()
            let ceiling = FrameSilencer.maximumDependency(isMPEG1: index.header.isMPEG1)
            for frame in first..<audible.upperBound where available <= ceiling {
                guard available < Int(index.mainDataBegin[frame]) else { break }
                run.append(frame)
                available += index.payloadLength(of: frame)
            }
            // A silenced frame reads nothing, but decoders keep reservoir bytes
            // only from a frame's data start on, so each one claims exactly the
            // history the first normal frame after the run still reaches into.
            let consumer = first + run.count
            let runPayload = run.reduce(0) { $0 + index.payloadLength(of: $1) }
            var history = 0
            for frame in run {
                let reach = consumer < audible.upperBound
                    ? Int(index.mainDataBegin[consumer]) - (runPayload - history)
                    : 0
                silenced[frame] = min(max(reach, 0), history)
                history += index.payloadLength(of: frame)
            }

            let audibleSilence = run.filter { $0 >= audible.lowerBound }.count
            if audibleSilence > 0 {
                let milliseconds = Int((Double(audibleSilence) * Double(spf) / Double(index.sampleRate) * 1000).rounded())
                warnings.append(position == 0
                    ? .silenceAtStart(milliseconds: milliseconds)
                    : .silenceAtSplice(milliseconds: milliseconds))
            }
            written.append(first..<audible.upperBound)
            nextContiguous = audible.upperBound
        }
        guard !written.isEmpty else {
            throw CutterError.unsupportedFormat("выделение слишком короткое для обрезки без потерь")
        }

        var audio = Data()
        var lengths = [Int32]()
        lengths.reserveCapacity(written.reduce(0) { $0 + $1.count })
        audio.reserveCapacity(index.audioByteCount)
        index.bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for range in written {
                for frame in range {
                    let start = Int(index.offsets[frame])
                    let length = Int(index.lengths[frame])
                    lengths.append(Int32(length))
                    if let mainDataBegin = silenced[frame] {
                        var bytes = Array(raw[start..<(start + length)])
                        FrameSilencer.silence(&bytes, mainDataBegin: mainDataBegin)
                        audio.append(contentsOf: bytes)
                    } else {
                        audio.append(contentsOf: UnsafeRawBufferPointer(rebasing: raw[start..<(start + length)]))
                    }
                }
            }
        }

        let template = try XingHeader.make(
            from: try makeHeader(),
            frameLengths: lengths,
            encoderDelay: encoderDelay,
            encoderPadding: encoderPadding,
            audioBytes: audio
        )

        var output = Data()
        output.reserveCapacity(index.id3v2Length + template.count + audio.count)
        output.append(index.bytes.prefix(index.id3v2Length))
        output.append(contentsOf: template)
        output.append(audio)

        return Result(
            data: output,
            frameCount: lengths.count,
            encoderDelay: encoderDelay,
            silencedFrameCount: silenced.count,
            warnings: warnings
        )
    }

    /// Frames of pre-roll to hide before the first audible frame.
    ///
    /// Two let the frame right before it decode as well, so its overlap into
    /// first audible samples is right; more only help when frames are small
    /// (low bitrates). The delay budget sets the ceiling: together with the
    /// skip it has to stay below what readers of the LAME tag accept.
    static func preRoll(before frame: Int, leadingSkip: Int, index: MP3StreamIndex) -> Int {
        let budget = max(maxEncoderDelay - leadingSkip, 0)
        let limit = min(frame, budget / index.samplesPerFrame)
        guard limit > 1 else { return limit }
        var preRoll = 2
        while preRoll < limit {
            if covered(index, frame: frame - 1, by: preRoll - 1),
               covered(index, frame: frame, by: preRoll) {
                break
            }
            preRoll += 1
        }
        return preRoll
    }

    /// True when the `count` frames before `frame` carry all the bytes it reads back.
    static func covered(_ index: MP3StreamIndex, frame: Int, by count: Int) -> Bool {
        count > 0 && index.reservoirIsCovered(from: frame - count, to: frame)
    }
}

private extension Range where Bound == Int {
    func clamped(to limits: ClosedRange<Int>) -> Range<Int> {
        let lower = Swift.min(Swift.max(lowerBound, limits.lowerBound), limits.upperBound)
        let upper = Swift.min(Swift.max(upperBound, lower), limits.upperBound)
        return lower..<upper
    }
}
