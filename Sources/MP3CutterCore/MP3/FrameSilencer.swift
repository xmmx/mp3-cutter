import Foundation

/// Turns an MP3 audio frame into one that decodes to silence without touching
/// its payload.
///
/// An MP3 frame reads the start of its data from bytes that earlier frames
/// left in the bit reservoir. Where a stream begins or is spliced, those bytes
/// are missing and the frame would decode into noise. The *side information*
/// sits inside the frame itself, though: reduced to zeros it describes digital
/// silence that reads nothing, while the payload bytes still go into the
/// reservoir for the frames after. Those then decode bit-exactly.
public enum FrameSilencer {
    /// Largest `main_data_begin` the formats allow.
    public static func maximumDependency(isMPEG1: Bool) -> Int { isMPEG1 ? 511 : 255 }

    /// Zeroes the side information of `frame` in place, keeping the header, the
    /// payload and the frame length. Returns false for anything that is not a
    /// complete Layer III audio frame.
    ///
    /// - Parameter mainDataBegin: how many bytes before its own payload the
    ///   frame claims to read. It reads none, but decoders throw away reservoir
    ///   bytes that lie before a frame's data start, so the value has to reach
    ///   back far enough for the frames that come after. Zero at a splice or a
    ///   stream start, where there is nothing before the frame to keep.
    @discardableResult
    public static func silence(_ frame: inout [UInt8], mainDataBegin: Int) -> Bool {
        guard frame.count >= 4,
              let header = MP3Header(byte0: frame[0], byte1: frame[1], byte2: frame[2], byte3: frame[3])
        else { return false }
        let sideInfo = header.hasCRC ? 6 : 4
        let end = sideInfo + header.sideInfoLength
        guard frame.count >= end, (0...maximumDependency(isMPEG1: header.isMPEG1)).contains(mainDataBegin) else { return false }

        for index in sideInfo..<end {
            frame[index] = 0
        }
        // main_data_begin: 9 bits for MPEG-1, 8 for MPEG-2/2.5.
        let width = header.isMPEG1 ? 9 : 8
        for bit in 0..<width where (mainDataBegin >> (width - 1 - bit)) & 1 == 1 {
            frame[sideInfo + bit / 8] |= 1 << (7 - UInt8(bit % 8))
        }
        if header.hasCRC {
            // Header bytes 2 and 3 followed by the side information, starting from 0xFFFF.
            var crc = CRC16.checksum([frame[2], frame[3]], initial: 0xFFFF)
            crc = CRC16.checksum(Data(frame[6..<end]), initial: crc)
            frame[4] = UInt8(crc >> 8)
            frame[5] = UInt8(crc & 0xFF)
        }
        return true
    }
}
