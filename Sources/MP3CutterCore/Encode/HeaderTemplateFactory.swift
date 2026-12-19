import Foundation

/// Produces the Xing/Info frame that heads a losslessly re-assembled stream.
public enum HeaderTemplateFactory {
    /// Reuses the source's own header frame when it is complete, so encoder
    /// details such as the LAME version and ReplayGain survive the cut.
    public static func make(for index: MP3StreamIndex) throws -> [UInt8] {
        if let range = index.vbrHeaderRange {
            let frame = Array(index.bytes[range])
            if XingHeader.layout(of: frame) != nil {
                return frame
            }
        }
        return try generate(
            sampleRate: index.sampleRate,
            channels: index.header.isMono ? 1 : 2,
            constantBitrate: index.isConstantBitrate ? Int(index.bitrates[0]) : nil
        )
    }

    /// Lets LAME build a fresh header frame by encoding a moment of silence.
    public static func generate(sampleRate: Int, channels: Int, constantBitrate: Int?) throws -> [UInt8] {
        let quality: MP3Quality = constantBitrate.map { MP3Quality.cbr($0) } ?? .vbr(0)
        let encoder = try LameEncoder(sampleRate: sampleRate, channels: channels, quality: quality)
        let silence = [Float](repeating: 0, count: 4 * 1152)
        _ = try silence.withUnsafeBufferPointer { pointer in
            try encoder.encode(left: pointer.baseAddress!, right: channels == 2 ? pointer.baseAddress! : nil, frames: silence.count)
        }
        _ = try encoder.flush()
        return try encoder.headerFrame()
    }
}
