/// A parsed MPEG audio frame header. Only Layer III is supported.
public struct MP3Header: Equatable, Sendable {
    public enum ChannelMode: UInt8, Sendable {
        case stereo = 0
        case jointStereo = 1
        case dualChannel = 2
        case mono = 3
    }

    /// Bitrate tables in kbps, indexed by the 4-bit header field.
    /// Keys are the raw version bits: 3 = MPEG-1, 2 = MPEG-2, 0 = MPEG-2.5.
    public static let bitrates: [UInt8: [Int]] = [
        3: [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0],
        2: [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0],
        0: [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0],
    ]

    public static let sampleRates: [UInt8: [Int]] = [
        3: [44100, 48000, 32000],
        2: [22050, 24000, 16000],
        0: [11025, 12000, 8000],
    ]

    /// Raw version bits from the header: 3 = MPEG-1, 2 = MPEG-2, 0 = MPEG-2.5.
    public let versionBits: UInt8
    public let channelMode: ChannelMode
    public let bitrateIndex: UInt8
    public let sampleRateIndex: UInt8
    public let hasPadding: Bool
    /// False when a 16-bit CRC follows the header.
    public let hasCRC: Bool

    /// Returns nil unless the four bytes are a valid Layer III header.
    public init?(byte0: UInt8, byte1: UInt8, byte2: UInt8, byte3: UInt8) {
        guard byte0 == 0xFF, byte1 & 0xE0 == 0xE0 else { return nil }
        let version = (byte1 >> 3) & 3
        guard version != 1 else { return nil }
        guard (byte1 >> 1) & 3 == 1 else { return nil }
        let bitrateIndex = (byte2 >> 4) & 0xF
        guard (1...14).contains(bitrateIndex) else { return nil }
        let sampleRateIndex = (byte2 >> 2) & 3
        guard sampleRateIndex != 3 else { return nil }

        self.versionBits = version
        self.hasCRC = byte1 & 1 == 0
        self.bitrateIndex = bitrateIndex
        self.sampleRateIndex = sampleRateIndex
        self.hasPadding = byte2 & 0x2 != 0
        guard let mode = ChannelMode(rawValue: byte3 >> 6) else { return nil }
        self.channelMode = mode
    }

    public var isMPEG1: Bool { versionBits == 3 }
    public var isMono: Bool { channelMode == .mono }
    public var samplesPerFrame: Int { isMPEG1 ? 1152 : 576 }
    public var sampleRate: Int { Self.sampleRates[versionBits]![Int(sampleRateIndex)] }
    public var bitrateKbps: Int { Self.bitrates[versionBits]![Int(bitrateIndex)] }

    /// Size of the side info block that follows the header and optional CRC.
    public var sideInfoLength: Int {
        switch (isMPEG1, isMono) {
        case (true, true): 17
        case (true, false): 32
        case (false, true): 9
        case (false, false): 17
        }
    }

    /// Possible frame lengths in bytes, the common one first. For MPEG-2/2.5
    /// at 8/16/24 kbps some encoders use the MPEG-1 factor, so both lengths
    /// are offered and the caller picks the one that lands on a valid header.
    public var candidateFrameLengths: [Int] {
        func length(factor: Int) -> Int {
            factor * bitrateKbps * 1000 / sampleRate + (hasPadding ? 1 : 0)
        }
        if isMPEG1 {
            return [length(factor: 144)]
        }
        let lowBitrate = bitrateKbps <= 24
        let regular = length(factor: 72)
        let wide = length(factor: 144)
        return lowBitrate ? [regular, wide] : [regular]
    }

    /// True when both headers describe frames of the same stream.
    public func belongsTo(sameStreamAs other: MP3Header) -> Bool {
        versionBits == other.versionBits && sampleRateIndex == other.sampleRateIndex
    }
}
