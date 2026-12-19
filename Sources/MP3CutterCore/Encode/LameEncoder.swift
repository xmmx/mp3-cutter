import CLame
import Foundation

/// Stateful MP3 encoder wrapping LAME. One instance encodes one stream; feed
/// it planar float samples with `encode`, then call `flush` once.
public final class LameEncoder: @unchecked Sendable {
    private let handle: OpaquePointer
    private var output = [UInt8]()

    /// Delay in input samples that LAME reports in its LAME tag (576).
    public static let encoderDelay = 576

    public let sampleRate: Int
    public let channelCount: Int

    public init(sampleRate: Int, channels: Int, quality: MP3Quality) throws {
        guard let handle = lame_init() else {
            throw CutterError.encoderFailure(code: -1)
        }

        lame_set_in_samplerate(handle, Int32(sampleRate))
        lame_set_num_channels(handle, Int32(channels))
        lame_set_quality(handle, 2)
        lame_set_write_id3tag_automatic(handle, 0)
        lame_set_bWriteVbrTag(handle, 1)

        let maxBitrate = MP3Quality.maxBitrate(forSampleRate: sampleRate)
        switch quality {
        case .vbr(let n):
            lame_set_VBR(handle, vbr_default)
            lame_set_VBR_quality(handle, Float(n))
        case .abr(let kbps):
            lame_set_VBR(handle, vbr_abr)
            lame_set_VBR_mean_bitrate_kbps(handle, Int32(min(kbps, maxBitrate)))
        case .cbr(let kbps):
            lame_set_VBR(handle, vbr_off)
            lame_set_brate(handle, Int32(min(kbps, maxBitrate)))
        }

        let status = lame_init_params(handle)
        guard status == 0 else {
            lame_close(handle)
            throw CutterError.encoderFailure(code: Int(status))
        }

        self.handle = handle
        self.sampleRate = sampleRate
        self.channelCount = channels
    }

    deinit {
        lame_close(handle)
    }

    /// Encodes `frames` samples per channel. `right` must be nil for mono.
    /// Returns whatever MP3 bytes are complete at this point (possibly none).
    public func encode(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames: Int) throws -> [UInt8] {
        let capacity = Int(1.25 * Double(frames)) + 7200
        if output.count < capacity {
            output = [UInt8](repeating: 0, count: capacity)
        }
        let written = lame_encode_buffer_ieee_float(handle, left, right, Int32(frames), &output, Int32(capacity))
        guard written >= 0 else {
            throw CutterError.encoderFailure(code: Int(written))
        }
        return Array(output[0..<Int(written)])
    }

    /// Flushes the tail of the stream, including the Xing/LAME header frame.
    public func flush() throws -> [UInt8] {
        let capacity = 7200
        if output.count < capacity {
            output = [UInt8](repeating: 0, count: capacity)
        }
        let written = lame_encode_flush(handle, &output, Int32(capacity))
        guard written >= 0 else {
            throw CutterError.encoderFailure(code: Int(written))
        }
        return Array(output[0..<Int(written)])
    }

    /// The completed Xing/LAME header frame, available after `flush`.
    ///
    /// LAME starts every stream with a zero-filled placeholder of the same
    /// length and only reveals the real header at the end, so the caller must
    /// overwrite the first bytes of the stream with what this returns.
    public func headerFrame() throws -> [UInt8] {
        let size = lame_get_lametag_frame(handle, nil, 0)
        guard size > 0 else {
            throw CutterError.encoderFailure(code: -3)
        }
        var buffer = [UInt8](repeating: 0, count: Int(size))
        let written = lame_get_lametag_frame(handle, &buffer, size)
        guard written > 0 else {
            throw CutterError.encoderFailure(code: -3)
        }
        return Array(buffer[0..<Int(written)])
    }
}
