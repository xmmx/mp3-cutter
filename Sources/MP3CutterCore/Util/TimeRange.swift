import Foundation

/// A half-open interval of time in seconds.
public struct TimeRange: Equatable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval

    public init(start: TimeInterval, end: TimeInterval) {
        self.start = start
        self.end = max(start, end)
    }

    public var duration: TimeInterval { end - start }

    public func contains(_ time: TimeInterval) -> Bool {
        time >= start && time < end
    }

    public func clamped(to limits: ClosedRange<TimeInterval>) -> TimeRange {
        let start = Swift.min(Swift.max(start, limits.lowerBound), limits.upperBound)
        let end = Swift.min(Swift.max(end, start), limits.upperBound)
        return TimeRange(start: start, end: end)
    }

    public static let zero = TimeRange(start: 0, end: 0)
}
