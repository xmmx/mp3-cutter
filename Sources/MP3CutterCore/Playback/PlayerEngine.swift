import AVFoundation
import Foundation
import Observation

/// Plays the edited result through AVAudioEngine. Stretches without fades are
/// streamed straight from the file, so long recordings do not eat memory.
@Observable
@MainActor
public final class PlayerEngine {
    public enum Status: Equatable, Sendable {
        case idle, playing, paused
    }

    public private(set) var status = Status.idle
    /// Whether the played range starts over when it ends.
    public var isLooping = false
    /// Called when playback reaches the end without looping.
    public var onFinished: (@MainActor () -> Void)?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var source: AudioSource?
    private var timeline: OutputTimeline?
    /// Output-time range being played.
    private var range: TimeRange = .zero
    /// Output position while not playing.
    private var restPosition: TimeInterval = 0
    /// Output position heard at `anchorSample` on the player's clock.
    private var anchorPosition: TimeInterval = 0
    private var anchorSample: Int64 = 0
    /// Number of the queue scheduled last; see `finishIteration(of:)`.
    private var queuedID = 0

    public init() {
        engine.attach(player)
    }

    /// Current position in output time.
    public var position: TimeInterval {
        guard status == .playing, engine.isRunning,
              let nodeTime = player.lastRenderTime,
              let playerTime = player.playerTime(forNodeTime: nodeTime) else {
            return restPosition
        }
        return anchorPosition + Double(playerTime.sampleTime - anchorSample) / sampleRate
    }

    public var sampleRate: Double { source?.sampleRate ?? 44100 }

    public func load(url: URL) throws {
        stop()
        let source = try AudioSource(url: url)
        self.source = source
        engine.connect(player, to: engine.mainMixerNode, format: source.format)
        engine.prepare()
    }

    /// Plays output range `range` of `timeline`, starting at `position`.
    public func play(timeline: OutputTimeline, range: TimeRange, from position: TimeInterval? = nil) throws {
        guard source != nil else { return }
        self.timeline = timeline
        self.range = range.clamped(to: 0...max(timeline.duration, 0))
        let start = min(max(position ?? range.start, self.range.start), self.range.end)
        try startPlayback(at: start)
    }

    private func startPlayback(at start: TimeInterval) throws {
        try schedule(from: start)
        if !engine.isRunning {
            try engine.start()
        }
        anchorPosition = start
        anchorSample = 0
        player.play()
        status = .playing
    }

    public func pause() {
        guard status == .playing else { return }
        restPosition = position
        player.pause()
        status = .paused
    }

    public func resume() throws {
        guard status == .paused else { return }
        if !engine.isRunning {
            try engine.start()
        }
        anchorPosition = restPosition
        anchorSample = currentPlayerSample ?? 0
        player.play()
        status = .playing
    }

    public func stop() {
        player.stop()
        status = .idle
        restPosition = range.start
        anchorPosition = range.start
        anchorSample = currentPlayerSample ?? 0
    }

    /// Jumps to an output position, keeping the playback state.
    public func seek(to position: TimeInterval) throws {
        guard let timeline else { return }
        let target = min(max(position, 0), timeline.duration)
        if status == .playing {
            try startPlayback(at: target)
        } else {
            restPosition = target
            anchorPosition = target
        }
    }

    /// Applies a changed edit without losing the playhead when that is possible.
    public func update(timeline: OutputTimeline, range: TimeRange) {
        self.timeline = timeline
        let clamped = range.clamped(to: 0...max(timeline.duration, 0))
        guard status != .idle else {
            self.range = clamped
            return
        }
        let current = position
        self.range = clamped
        let from = clamped.contains(current) ? current : clamped.start
        if status == .playing {
            try? startPlayback(at: from)
        } else {
            restPosition = from
            anchorPosition = from
            try? schedule(from: from)
        }
    }

    private var currentPlayerSample: Int64? {
        guard let nodeTime = player.lastRenderTime else { return nil }
        return player.playerTime(forNodeTime: nodeTime)?.sampleTime
    }

    private func schedule(from position: TimeInterval) throws {
        guard let source, let timeline else { return }
        player.stop()
        queuedID += 1
        let id = queuedID

        let sampleRate = source.sampleRate
        let from = PcmProcessor.frame(position, sampleRate)
        let to = min(PcmProcessor.frame(range.end, sampleRate), PcmProcessor.frameLimit(timeline, source: source))
        let items = PlaybackPlanner.items(timeline: timeline, sampleRate: sampleRate, from: from, to: to)

        // Resolve everything first so the last queued piece knows it is last.
        enum Queued {
            case segment(start: Int64, frames: AVAudioFrameCount)
            case buffer(AVAudioPCMBuffer)
        }
        var queue = [Queued]()
        for item in items {
            switch item {
            case .segment(let sourceStart, let frames):
                let available = source.reportedFrameCount - sourceStart
                if available > 0 {
                    queue.append(.segment(start: sourceStart, frames: AVAudioFrameCount(min(frames, available))))
                }
            case .processed(let outputStart, let frames):
                if let buffer = try PcmProcessor.render(timeline: timeline, source: source, from: outputStart, to: outputStart + frames),
                   buffer.frameLength > 0 {
                    queue.append(.buffer(buffer))
                }
            }
        }

        /// Ending the old queue early must not end the playback that replaced it.
        let onEnd: @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void = { [weak self] _ in self?.handleEnd(of: id) }
        for (index, piece) in queue.enumerated() {
            let isLast = index == queue.count - 1
            switch piece {
            case .segment(let start, let frames):
                if isLast {
                    player.scheduleSegment(source.file, startingFrame: start, frameCount: frames, at: nil,
                                           completionCallbackType: .dataPlayedBack, completionHandler: onEnd)
                } else {
                    player.scheduleSegment(source.file, startingFrame: start, frameCount: frames, at: nil)
                }
            case .buffer(let buffer):
                if isLast {
                    player.scheduleBuffer(buffer, at: nil, options: [],
                                          completionCallbackType: .dataPlayedBack, completionHandler: onEnd)
                } else {
                    player.scheduleBuffer(buffer, at: nil)
                }
            }
        }
        if queue.isEmpty, let empty = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: 0) {
            player.scheduleBuffer(empty, at: nil, options: [], completionCallbackType: .dataPlayedBack, completionHandler: onEnd)
        }
    }

    /// Called by AVFoundation on one of its own threads.
    private nonisolated func handleEnd(of id: Int) {
        Task { @MainActor in
            self.finishIteration(of: id)
        }
    }

    private func finishIteration(of id: Int) {
        // Stopping the node to queue something else makes AVFoundation report
        // the old queue as played back, right after the new one has started.
        guard status == .playing, id == queuedID else { return }
        if isLooping {
            try? startPlayback(at: range.start)
        } else {
            player.stop()
            status = .idle
            restPosition = range.start
            anchorPosition = range.start
            onFinished?()
        }
    }
}
