import Foundation

/// Shape of the volume ramp of a fade.
public enum FadeCurve: String, CaseIterable, Codable, Sendable, Identifiable {
    case linear
    case smooth
    case exponential
    case logarithmic

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .linear: "Линейная"
        case .smooth: "Плавная"
        case .exponential: "Экспоненциальная"
        case .logarithmic: "Логарифмическая"
        }
    }

    /// Gain of a fade-in at `progress` 0…1: silence at 0, full volume at 1.
    public func gain(progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        switch self {
        case .linear:
            return t
        case .smooth:
            return sin(t * Double.pi / 2)
        case .exponential:
            // Linear in decibels, from -87 dB to 0 dB.
            let floor = exp(-10.0)
            return (exp(10.0 * (t - 1)) - floor) / (1 - floor)
        case .logarithmic:
            return log(1 + 99 * t) / log(100)
        }
    }
}

/// One fade: whether it is on and how long it lasts.
public struct Fade: Equatable, Sendable, Codable {
    public var isEnabled: Bool
    public var duration: TimeInterval

    public init(isEnabled: Bool = false, duration: TimeInterval = 1.0) {
        self.isEnabled = isEnabled
        self.duration = duration
    }

    public static let off = Fade()
    public static let maximumDuration: TimeInterval = 15
}

/// All fade settings of an edit.
public struct FadeSettings: Equatable, Sendable, Codable {
    public var fadeIn: Fade
    public var fadeOut: Fade
    public var curve: FadeCurve
    public var crossfadeEnabled: Bool
    public var crossfadeDuration: TimeInterval

    public init(
        fadeIn: Fade = .off,
        fadeOut: Fade = .off,
        curve: FadeCurve = .smooth,
        crossfadeEnabled: Bool = true,
        crossfadeDuration: TimeInterval = 0.010
    ) {
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.curve = curve
        self.crossfadeEnabled = crossfadeEnabled
        self.crossfadeDuration = crossfadeDuration
    }

    /// True when fades force a re-encode of an MP3.
    public var hasFades: Bool { fadeIn.isEnabled || fadeOut.isEnabled }
}
