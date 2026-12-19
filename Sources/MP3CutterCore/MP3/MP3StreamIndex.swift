import Foundation

/// Information read from a Xing/Info header frame.
public struct VBRHeader: Sendable, Equatable {
    public enum Tag: String, Sendable {
        case xing = "Xing"
        case info = "Info"
    }

    public let tag: Tag
    public let frames: Int?
    public let bytes: Int?
    public let toc: [UInt8]?
    /// Encoder delay and padding from the LAME tag; nil when absent or untrusted.
    public let encoderDelay: Int?
    public let encoderPadding: Int?
}

/// A frame-by-frame map of the audio frames of an MP3 stream.
public struct MP3StreamIndex: Sendable {
    public let bytes: Data
    /// Length of the leading ID3v2 tag, zero when absent.
    public let id3v2Length: Int
    /// Byte range of the Xing/Info frame, when the stream starts with one.
    public let vbrHeaderRange: Range<Int>?
    public let vbrHeader: VBRHeader?
    public let header: MP3Header
    public let sampleRate: Int
    public let samplesPerFrame: Int
    public let offsets: [Int32]
    public let lengths: [Int32]
    /// Bits carried over from earlier frames that each frame depends on.
    public let mainDataBegin: [UInt16]
    public let bitrates: [UInt16]

    public var frameCount: Int { offsets.count }
    public var totalSamples: Int64 { Int64(offsets.count) * Int64(samplesPerFrame) }
    public var audioByteCount: Int { lengths.reduce(0) { $0 + Int($1) } }
    public var isConstantBitrate: Bool { bitrates.allSatisfy { $0 == bitrates.first } }
    public var audioFrameRange: Range<Int> { 0..<offsets.count }

    /// Decoder latency every MP3 decoder adds on top of the encoder delay.
    public static let decoderDelay = 528 + 1

    /// Parses the leading ID3v2 tag.
    public static func id3v2Length(in data: Data) -> Int {
        guard data.count >= 10 else { return 0 }
        let prefix = data.prefix(10)
        let b = Array(prefix)
        guard b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 else { return 0 }
        let size = Int(b[6] & 0x7F) << 21 | Int(b[7] & 0x7F) << 14 | Int(b[8] & 0x7F) << 7 | Int(b[9] & 0x7F)
        let hasFooter = b[5] & 0x10 != 0
        return min(data.count, 10 + size + (hasFooter ? 10 : 0))
    }

    /// Walks the stream frame by frame. Throws when no coherent frame chain is found.
    public static func scan(_ data: Data) throws -> MP3StreamIndex {
        guard data.count >= 8 else {
            throw CutterError.unsupportedFormat("файл не содержит MP3-кадров")
        }

        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> MP3StreamIndex in
            let count = raw.count
            func byte(_ index: Int) -> UInt8 { raw[index] }
            func matches(_ text: String, at index: Int) -> Bool {
                index >= 0 && index + text.utf8.count <= count
                    && text.utf8.enumerated().allSatisfy { byte(index + $0.offset) == $0.element }
            }
            func header(at index: Int) -> MP3Header? {
                guard index >= 0, index + 4 <= count else { return nil }
                return MP3Header(byte0: byte(index), byte1: byte(index + 1), byte2: byte(index + 2), byte3: byte(index + 3))
            }
            func be32(_ index: Int) -> UInt32 {
                UInt32(byte(index)) << 24 | UInt32(byte(index + 1)) << 16 | UInt32(byte(index + 2)) << 8 | UInt32(byte(index + 3))
            }

            var position = id3v2Length(in: data)
            var limit = count
            if matches("TAG", at: limit - 128) { limit -= 128 }
            if matches("APETAGEX", at: limit - 32) {
                // Footer: ID(8) version(4) size(4) items(4) flags(4); size excludes the footer.
                let size = Int(byte(limit - 20)) | Int(byte(limit - 19)) << 8 | Int(byte(limit - 18)) << 16 | Int(byte(limit - 17)) << 24
                limit -= min(limit, size + 32)
            }

            var streamHeader: MP3Header?
            var vbrRange: Range<Int>?
            var vbrHeader: VBRHeader?
            var offsets = [Int32]()
            var lengths = [Int32]()
            var reservoir = [UInt16]()
            var bitrates = [UInt16]()

            // A position is trusted as a frame start when its header fits the
            // stream and a following header can be found at a plausible offset.
            func isFrameStart(_ index: Int) -> Bool {
                guard let candidate = header(at: index) else { return false }
                if let streamHeader, !candidate.belongsTo(sameStreamAs: streamHeader) { return false }
                for length in candidate.candidateFrameLengths {
                    if index + length + 4 > limit { return true }
                    if let next = header(at: index + length), next.belongsTo(sameStreamAs: candidate) { return true }
                }
                return false
            }

            while position + 4 <= limit {
                var index = position
                while index + 4 <= limit, !(byte(index) == 0xFF && byte(index + 1) & 0xE0 == 0xE0) {
                    index += 1
                }
                guard index + 4 <= limit, let frameHeader = header(at: index) else {
                    position = index + 1
                    continue
                }

                if let streamHeader, !frameHeader.belongsTo(sameStreamAs: streamHeader) {
                    position = index + 1
                    continue
                }
                guard let length = frameHeader.candidateFrameLengths.first(where: { length in
                    index + length + 4 > limit || isFrameStart(index + length)
                }) else {
                    position = index + 1
                    continue
                }

                let sideInfo = index + 4 + (frameHeader.hasCRC ? 2 : 0)
                guard sideInfo + 2 <= count else { break }

                if streamHeader == nil {
                    streamHeader = frameHeader
                    // The first frame may be a Xing/Info header rather than audio.
                    let tagOffset = index + 4 + frameHeader.sideInfoLength - (frameHeader.hasCRC ? 2 : 0)
                    if tagOffset + 4 <= count, matches("Xing", at: tagOffset) || matches("Info", at: tagOffset) {
                        vbrRange = index..<(index + length)
                        var cursor = tagOffset + 4
                        let flags = be32(cursor)
                        cursor += 4
                        var frames: Int?
                        var byteCount: Int?
                        var toc: [UInt8]?
                        if flags & 0x1 != 0 { frames = Int(be32(cursor)); cursor += 4 }
                        if flags & 0x2 != 0 { byteCount = Int(be32(cursor)); cursor += 4 }
                        if flags & 0x4 != 0 {
                            toc = (0..<100).map { byte(cursor + $0) }
                            cursor += 100
                        }
                        if flags & 0x8 != 0 { cursor += 4 }
                        var delay: Int?
                        var padding: Int?
                        if flags == 0xF, cursor + 36 <= count {
                            let name = String(bytes: (0..<9).map { byte(cursor + $0) }, encoding: .ascii) ?? ""
                            let trusted = ["LAME", "Lavc", "Lavf", "LAMA"].contains { name.hasPrefix($0) }
                            let candidateDelay = Int(byte(cursor + 21)) << 4 | Int(byte(cursor + 22)) >> 4
                            let candidatePadding = Int(byte(cursor + 22) & 0x0F) << 8 | Int(byte(cursor + 23))
                            if trusted, candidateDelay <= 3000, candidatePadding <= 3000 {
                                delay = candidateDelay
                                padding = candidatePadding
                            }
                        }
                        vbrHeader = VBRHeader(
                            tag: matches("Xing", at: tagOffset) ? .xing : .info,
                            frames: frames,
                            bytes: byteCount,
                            toc: toc,
                            encoderDelay: delay,
                            encoderPadding: padding
                        )
                        position = index + length
                        continue
                    }
                }

                offsets.append(Int32(index))
                lengths.append(Int32(length))
                // main_data_begin: 9 bits for MPEG-1, 8 for MPEG-2/2.5.
                reservoir.append(frameHeader.isMPEG1
                    ? UInt16(Int(byte(sideInfo)) << 1 | Int(byte(sideInfo + 1)) >> 7)
                    : UInt16(byte(sideInfo)))
                bitrates.append(UInt16(frameHeader.bitrateKbps))
                position = index + length
            }

            guard let streamHeader, !offsets.isEmpty else {
                throw CutterError.unsupportedFormat("не удалось разобрать MP3-кадры")
            }

            return MP3StreamIndex(
                bytes: data,
                id3v2Length: id3v2Length(in: data),
                vbrHeaderRange: vbrRange,
                vbrHeader: vbrHeader,
                header: streamHeader,
                sampleRate: streamHeader.sampleRate,
                samplesPerFrame: streamHeader.samplesPerFrame,
                offsets: offsets,
                lengths: lengths,
                mainDataBegin: reservoir,
                bitrates: bitrates
            )
        }
    }

    /// Returns the frames' byte ranges as slices of `bytes`, in order.
    public func frameRange(_ frames: Range<Int>) -> Range<Int> {
        guard let first = frames.first, let last = frames.last, frames.upperBound <= frameCount else { return 0..<0 }
        return Int(offsets[first])..<(Int(offsets[last]) + Int(lengths[last]))
    }

    /// Bytes of main data a frame carries after its header and side info. The
    /// tail of these bytes is what later frames keep in their bit reservoir.
    public func payloadLength(of frame: Int) -> Int {
        let overhead = 4 + header.sideInfoLength + (header.hasCRC ? 2 : 0)
        return max(0, Int(lengths[frame]) - overhead)
    }

    /// True when the frames in `start..<target` carry enough bytes to fill the
    /// bit reservoir that `target` reads from, so that `target` decodes exactly
    /// even though decoding begins at `start`.
    public func reservoirIsCovered(from start: Int, to target: Int) -> Bool {
        guard start >= 0, target > start, target < frameCount else { return false }
        var available = 0
        for frame in start..<target {
            available += payloadLength(of: frame)
        }
        return available >= Int(mainDataBegin[target])
    }
}
