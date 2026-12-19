import Foundation

/// What the edited result sounds like: which parts of the source are kept, where
/// they land in the output, and how they are mixed. Shared by playback preview
/// and export so both apply exactly the same fades.
public struct OutputTimeline: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        /// Range of source time that is kept.
        public var source: TimeRange
        /// Output time at which the segment starts.
        public var outputStart: TimeInterval
        /// Length of the crossfade ramp at the start of the segment, if any.
        public var leadIn: TimeInterval
        /// Length of the crossfade ramp at the end of the segment, if any.
        public var leadOut: TimeInterval

        public var outputEnd: TimeInterval { outputStart + source.duration }

        /// Mixing gain of this segment at output time `time`, from crossfades only.
        public func mixGain(at time: TimeInterval) -> Double {
            if leadIn > 0, time < outputStart + leadIn {
                return min(max((time - outputStart) / leadIn, 0), 1)
            }
            if leadOut > 0, time > outputEnd - leadOut {
                return min(max((outputEnd - time) / leadOut, 0), 1)
            }
            return 1
        }
    }

    public let sourceDuration: TimeInterval
    public let segments: [Segment]
    public let fadeIn: Fade
    public let fadeOut: Fade
    public let curve: FadeCurve
    public let duration: TimeInterval

    /// Gain from the fade in/out at output time `time`.
    public func fadeGain(at time: TimeInterval) -> Double {
        var gain = 1.0
        if fadeIn.isEnabled, fadeIn.duration > 0, time < fadeIn.duration {
            gain *= curve.gain(progress: time / fadeIn.duration)
        }
        if fadeOut.isEnabled, fadeOut.duration > 0 {
            let remaining = duration - time
            if remaining < fadeOut.duration {
                gain *= curve.gain(progress: remaining / fadeOut.duration)
            }
        }
        return gain
    }

    /// Source time played at output time `time`, or nil outside the output.
    /// Inside a crossfade this is the incoming segment.
    public func sourceTime(forOutputTime time: TimeInterval) -> TimeInterval? {
        guard time >= 0, time < duration else { return nil }
        for segment in segments.reversed() where time >= segment.outputStart {
            if time < segment.outputEnd {
                return segment.source.start + (time - segment.outputStart)
            }
        }
        return nil
    }

    /// Output time at which source time `time` is played, or nil when it is cut.
    public func outputTime(forSourceTime time: TimeInterval) -> TimeInterval? {
        for segment in segments.reversed() where time >= segment.source.start {
            if time < segment.source.end {
                return segment.outputStart + (time - segment.source.start)
            }
        }
        return nil
    }
}

/// The edit as the user sees it: selection, mode, fades and playhead.
public struct EditState: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable, Codable {
        /// Keep the selection, dropping everything before and after it.
        case keepSelection
        /// Drop the selection and join the parts around it.
        case removeSelection
    }

    public static let minimumSelection: TimeInterval = 0.05

    public var sourceDuration: TimeInterval
    public var selection: TimeRange
    public var mode: Mode
    public var fades: FadeSettings
    public var playhead: TimeInterval

    public init(
        sourceDuration: TimeInterval,
        selection: TimeRange? = nil,
        mode: Mode = .keepSelection,
        fades: FadeSettings = FadeSettings(),
        playhead: TimeInterval = 0
    ) {
        self.sourceDuration = sourceDuration
        self.selection = selection ?? TimeRange(start: 0, end: sourceDuration)
        self.mode = mode
        self.fades = fades
        self.playhead = playhead
        normalize()
    }

    /// The result of the edit in source time.
    public var timeline: OutputTimeline { OutputTimelineBuilder.make(from: self) }

    public var hasTrimming: Bool {
        selection.start > 0 || selection.end < sourceDuration
    }

    public var hasCrossfade: Bool {
        mode == .removeSelection && fades.crossfadeEnabled && hasTrimming && selection.start > 0 && selection.end < sourceDuration
    }

    public mutating func normalize() {
        selection = selection.clamped(to: 0...max(0, sourceDuration))
        if sourceDuration > Self.minimumSelection, selection.duration < Self.minimumSelection {
            let middle = min(max((selection.start + selection.end) / 2, Self.minimumSelection / 2), sourceDuration - Self.minimumSelection / 2)
            selection = TimeRange(start: middle - Self.minimumSelection / 2, end: middle + Self.minimumSelection / 2)
        }
        playhead = min(max(playhead, 0), sourceDuration)
        fades.fadeIn.duration = min(max(fades.fadeIn.duration, 0), Fade.maximumDuration)
        fades.fadeOut.duration = min(max(fades.fadeOut.duration, 0), Fade.maximumDuration)
        fades.crossfadeDuration = min(max(fades.crossfadeDuration, 0), 0.1)
    }

    public mutating func selectAll() {
        selection = TimeRange(start: 0, end: sourceDuration)
    }

    /// Moves the start marker, keeping the selection long enough to be useful.
    public mutating func setSelectionStart(_ time: TimeInterval) {
        let end = selection.end
        let upper = sourceDuration > Self.minimumSelection ? end - Self.minimumSelection : end
        selection = TimeRange(start: min(max(time, 0), upper), end: end)
        normalize()
    }

    /// Moves the end marker, keeping the selection long enough to be useful.
    public mutating func setSelectionEnd(_ time: TimeInterval) {
        let start = selection.start
        let lower = sourceDuration > Self.minimumSelection ? start + Self.minimumSelection : start
        selection = TimeRange(start: start, end: max(min(time, sourceDuration), lower))
        normalize()
    }

    /// Sets both markers, e.g. after dragging a new selection.
    public mutating func setSelection(_ range: TimeRange) {
        selection = range
        normalize()
    }

    public mutating func setPlayhead(_ time: TimeInterval) {
        playhead = min(max(time, 0), sourceDuration)
    }

    /// Output-time range the play button plays: the whole result when the edit
    /// changes which audio is heard, otherwise from the playhead.
    public var playRange: TimeRange {
        let duration = timeline.duration
        if hasTrimming {
            return TimeRange(start: 0, end: duration)
        }
        return TimeRange(start: min(playhead, duration), end: duration)
    }
}

enum OutputTimelineBuilder {
    static func make(from state: EditState) -> OutputTimeline {
        let selection = state.selection
        let end = state.sourceDuration
        var settings = state.fades

        var segments = [OutputTimeline.Segment]()

        switch state.mode {
        case .keepSelection:
            if selection.duration > 0 {
                segments.append(.init(source: selection, outputStart: 0, leadIn: 0, leadOut: 0))
            }
        case .removeSelection:
            let head = TimeRange(start: 0, end: selection.start)
            let tail = TimeRange(start: selection.end, end: end)
            var crossfade = state.hasCrossfade ? settings.crossfadeDuration : 0
            crossfade = min(crossfade, head.duration / 2, tail.duration / 2)
            if head.duration > 0 {
                segments.append(.init(source: head, outputStart: 0, leadIn: 0, leadOut: crossfade))
            }
            if tail.duration > 0 {
                segments.append(.init(source: tail, outputStart: max(0, head.duration - crossfade), leadIn: crossfade, leadOut: 0))
            }
        }

        let duration = segments.last?.outputEnd ?? 0
        settings.fadeIn.duration = min(settings.fadeIn.duration, duration / 2)
        settings.fadeOut.duration = min(settings.fadeOut.duration, duration / 2)

        return OutputTimeline(
            sourceDuration: end,
            segments: segments,
            fadeIn: settings.fadeIn,
            fadeOut: settings.fadeOut,
            curve: settings.curve,
            duration: duration
        )
    }
}
