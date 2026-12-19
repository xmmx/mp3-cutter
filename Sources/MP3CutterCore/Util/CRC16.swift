import Foundation

/// CRC-16 used by the LAME tag: polynomial x^16 + x^15 + x^2 + 1,
/// initial value 0, the same as LAME's `CRC_update_lookup`.
public enum CRC16 {
    private static let table: [UInt16] = (0..<256).map { index in
        var value = UInt16(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (value >> 1) ^ 0xA001 : value >> 1
        }
        return value
    }

    public static func checksum<S: Sequence>(_ bytes: S, initial: UInt16 = 0) -> UInt16
    where S.Element == UInt8 {
        var crc = initial
        for byte in bytes {
            crc = (crc >> 8) ^ table[Int((crc ^ UInt16(byte)) & 0xFF)]
        }
        return crc
    }

    public static func checksum(_ data: Data, initial: UInt16 = 0) -> UInt16 {
        data.withUnsafeBytes { raw in
            var crc = initial
            for i in 0..<raw.count {
                crc = (crc >> 8) ^ table[Int((crc ^ UInt16(raw[i])) & 0xFF)]
            }
            return crc
        }
    }
}
