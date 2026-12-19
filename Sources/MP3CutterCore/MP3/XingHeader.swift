import Foundation

/// Builds the Xing/Info frame that starts an MP3 stream so players know the
/// frame count, can seek, and can trim the encoder delay for gapless playback.
///
/// Layout, relative to the frame start (see LAME's `VbrTag.c`):
/// header(4) side info(9…32, minus 2 with CRC) tag(4) flags(4) frames(4)
/// bytes(4) TOC(100) quality(4) | LAME tag: encoder(9) … delay/padding(+21, 3)
/// … music length(+28, 4) music CRC(+32, 2) tag CRC(+34, 2).
public enum XingHeader {
    public struct Layout: Equatable, Sendable {
        public let tagOffset: Int
        public let lameTagOffset: Int
        public let frameLength: Int
    }

    /// All four flags (frames, bytes, TOC, quality) must be set for the LAME
    /// tag that follows to be where this code expects it.
    private static let requiredFlags: UInt32 = 0xF

    public static let tocEntries = 100

    /// Describes a Xing/Info frame that carries a complete LAME tag.
    public static func layout(of frame: [UInt8]) -> Layout? {
        guard let header = MP3Header(byte0: frame[0], byte1: frame[1], byte2: frame[2], byte3: frame[3]) else {
            return nil
        }
        let tagOffset = 4 + header.sideInfoLength - (header.hasCRC ? 2 : 0)
        guard frame.count >= tagOffset + 4 else { return nil }
        let tag = frame[tagOffset..<(tagOffset + 4)]
        guard tag.elementsEqual("Xing".utf8) || tag.elementsEqual("Info".utf8) else { return nil }
        let lameTagOffset = tagOffset + 4 + 4 + 4 + 4 + tocEntries + 4
        guard read32(frame, tagOffset + 4) == requiredFlags, frame.count >= lameTagOffset + 36 else { return nil }
        return Layout(tagOffset: tagOffset, lameTagOffset: lameTagOffset, frameLength: frame.count)
    }

    /// Copies `frame` and fills it with the values of a freshly assembled stream.
    /// - Parameters:
    ///   - frame: a Xing/Info frame to use as a template, e.g. from the source file.
    ///   - frameLengths: byte length of every audio frame of the new stream, in order.
    ///   - encoderDelay: samples to skip at the start, as written by the encoder.
    ///   - encoderPadding: samples to drop at the end.
    ///   - audioBytes: the audio frames themselves, used for the music CRC.
    public static func make(
        from frame: [UInt8],
        frameLengths: [Int32],
        encoderDelay: Int,
        encoderPadding: Int,
        audioBytes: Data
    ) throws -> [UInt8] {
        guard let layout = layout(of: frame) else {
            throw CutterError.unsupportedFormat("некорректный заголовок Xing/LAME")
        }

        var result = frame
        let frameCount = frameLengths.count
        let audioLength = frameLengths.reduce(0) { $0 + Int($1) }
        let streamLength = frame.count + audioLength

        write32(&result, layout.tagOffset + 8, UInt32(frameCount))
        write32(&result, layout.tagOffset + 12, UInt32(streamLength))

        // TOC entry i: position (0…255) of the frame at i% of the stream in time.
        var toc = [UInt8](repeating: 0, count: tocEntries)
        var cumulative = [Int](repeating: 0, count: frameCount + 1)
        for (index, length) in frameLengths.enumerated() {
            cumulative[index + 1] = cumulative[index] + Int(length)
        }
        for entry in 1..<tocEntries {
            let frameIndex = Int(Double(entry) * Double(frameCount) / Double(tocEntries))
            let point = Double(cumulative[frameIndex]) * 256 / Double(max(audioLength, 1))
            toc[entry] = UInt8(min(255, point.rounded(.down)))
        }
        result.replaceSubrange((layout.tagOffset + 16)..<(layout.tagOffset + 116), with: toc)

        let delay = min(max(encoderDelay, 0), 0xFFF)
        let padding = min(max(encoderPadding, 0), 0xFFF)
        result[layout.lameTagOffset + 21] = UInt8(delay >> 4)
        result[layout.lameTagOffset + 22] = UInt8((delay & 0xF) << 4 | padding >> 8)
        result[layout.lameTagOffset + 23] = UInt8(padding & 0xFF)

        let musicCRC = CRC16.checksum(audioBytes)
        write32(&result, layout.lameTagOffset + 28, UInt32(streamLength))
        write16(&result, layout.lameTagOffset + 32, musicCRC)
        let tagCRC = CRC16.checksum(result[0..<(layout.lameTagOffset + 34)])
        write16(&result, layout.lameTagOffset + 34, tagCRC)

        return result
    }

    private static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    private static func write32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(truncatingIfNeeded: value >> 24)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value)
    }

    private static func write16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value >> 8)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value)
    }
}
