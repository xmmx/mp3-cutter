/// Encoding parameters for the re-encode path, mirroring the LAME presets.
public enum MP3Quality: Hashable, Sendable, Codable {
    /// LAME `-V n`, 0 is the best (~245 kbps for stereo 44.1 kHz).
    case vbr(Int)
    /// Average bitrate in kbps.
    case abr(Int)
    /// Constant bitrate in kbps.
    case cbr(Int)

    public static let recommended = MP3Quality.vbr(0)

    /// The quality sized like the file being edited; shown as "как в исходнике".
    public static func matchingSource(_ source: MP3Info?) -> MP3Quality {
        source?.sourceMatchingQuality ?? .recommended
    }

    /// Presets offered in the interface, most useful first.
    public static let presets: [MP3Quality] = [.vbr(0), .vbr(2), .cbr(320), .cbr(256)]

    /// Highest bitrate a sample rate allows for Layer III.
    public static func maxBitrate(forSampleRate sampleRate: Int) -> Int {
        sampleRate >= 32000 ? 320 : 160
    }

    /// Short label for menus, e.g. "V0 (~245 kbps)".
    public var label: String {
        switch self {
        case .vbr(let n): "V\(n) (~\(Self.approxBitrates[n]) kbps)"
        case .abr(let kbps): "ABR \(kbps) kbps"
        case .cbr(let kbps): "\(kbps) kbps CBR"
        }
    }

    private static let approxBitrates = [245, 225, 190, 175, 165, 130, 115, 100, 85, 65]
}

extension MP3Quality: RawRepresentable {
    /// Stable name for storing the preset in preferences, e.g. "v0", "cbr320".
    public var rawValue: String {
        switch self {
        case .vbr(let n): "v\(n)"
        case .abr(let kbps): "abr\(kbps)"
        case .cbr(let kbps): "cbr\(kbps)"
        }
    }

    public init?(rawValue: String) {
        if rawValue.hasPrefix("v"), let n = Int(rawValue.dropFirst()) {
            self = .vbr(n)
        } else if rawValue.hasPrefix("abr"), let kbps = Int(rawValue.dropFirst(3)) {
            self = .abr(kbps)
        } else if rawValue.hasPrefix("cbr"), let kbps = Int(rawValue.dropFirst(3)) {
            self = .cbr(kbps)
        } else {
            return nil
        }
    }
}
