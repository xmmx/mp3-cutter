import Foundation

/// Splits the output of an edit into the pieces the player needs to schedule:
/// plain stretches of the source file as they are, and short stretches that
/// carry a fade or crossfade and have to be rendered with a gain ramp.
public enum PlaybackPlanner {
    public enum Item: Equatable, Sendable {
        /// Frames read straight from the source starting at `sourceStart`.
        case segment(sourceStart: Int64, frames: Int64)
        /// Output frames with a gain ramp that must be rendered first.
        case processed(outputStart: Int64, frames: Int64)
    }

    /// Output frame ranges where some gain other than 1 applies.
    public static func gainZones(timeline: OutputTimeline, sampleRate: Double) -> [Range<Int64>] {
        var zones = [Range<Int64>]()
        func add(_ start: TimeInterval, _ end: TimeInterval) {
            guard end > start else { return }
            zones.append(frame(start, sampleRate)..<frame(end, sampleRate))
        }
        if timeline.fadeIn.isEnabled {
            add(0, timeline.fadeIn.duration)
        }
        if timeline.fadeOut.isEnabled {
            add(timeline.duration - timeline.fadeOut.duration, timeline.duration)
        }
        for segment in timeline.segments {
            add(segment.outputStart, segment.outputStart + segment.leadIn)
            add(segment.outputEnd - segment.leadOut, segment.outputEnd)
        }
        return zones
    }

    public static func items(timeline: OutputTimeline, sampleRate: Double, from start: Int64, to requestedEnd: Int64) -> [Item] {
        // Never schedule past the end of the result.
        let end = min(requestedEnd, frame(timeline.duration, sampleRate))
        guard end > start else { return [] }

        let zones = gainZones(timeline: timeline, sampleRate: sampleRate)
        var cuts = Set([start, end])
        for zone in zones {
            if zone.upperBound > start, zone.lowerBound < end {
                cuts.insert(max(zone.lowerBound, start))
                cuts.insert(min(zone.upperBound, end))
            }
        }
        for segment in timeline.segments {
            let boundary = frame(segment.outputStart, sampleRate)
            if boundary > start, boundary < end { cuts.insert(boundary) }
        }
        let points = cuts.sorted()

        var items = [Item]()
        for (index, lower) in points.dropLast().enumerated() {
            let upper = points[index + 1]
            guard upper > lower else { continue }
            let needsGain = zones.contains { $0.lowerBound <= lower && $0.upperBound >= upper }
            if needsGain {
                items.append(.processed(outputStart: lower, frames: upper - lower))
            } else if let segment = timeline.segments.last(where: { lower >= frame($0.outputStart, sampleRate) }) {
                let sourceStart = frame(segment.source.start, sampleRate) + (lower - frame(segment.outputStart, sampleRate))
                items.append(.segment(sourceStart: sourceStart, frames: upper - lower))
            }
        }
        return items
    }

    private static func frame(_ time: TimeInterval, _ sampleRate: Double) -> Int64 {
        Int64((time * sampleRate).rounded())
    }
}
