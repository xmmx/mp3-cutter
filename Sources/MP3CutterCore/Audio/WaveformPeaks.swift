import Foundation

/// Min/max envelope of a recording, stored as a pyramid so any zoom level is
/// served from a precomputed array.
public struct WaveformPeaks: Sendable, Equatable {
    public struct Level: Sendable, Equatable {
        public let minima: [Float]
        public let maxima: [Float]
        var count: Int { minima.count }
    }

    /// Frames per bucket at the finest level.
    public static let finestBucketSize = 128
    /// Coarser levels are added until one has at most this many buckets.
    public static let coarsestBucketLimit = 2048

    public let sampleRate: Double
    public let frameCount: Int64
    /// `levels[0]` is the finest.
    public let levels: [Level]

    public var isEmpty: Bool { frameCount == 0 || levels.isEmpty }
    public var peak: Float {
        levels.first.map { level in
            Swift.max(level.maxima.max() ?? 0, -(level.minima.min() ?? 0))
        } ?? 0
    }

    public init(sampleRate: Double, frameCount: Int64, levels: [Level]) {
        self.sampleRate = sampleRate
        self.frameCount = frameCount
        self.levels = levels
    }

    /// Decodes `source` and reduces it to peaks. `progress` gets values 0…1.
    public static func build(
        from source: AudioSource,
        bucketSize: Int = finestBucketSize,
        progress: (@Sendable (Double) -> Void)? = nil,
        shouldCancel: @escaping () -> Bool = { false }
    ) throws -> WaveformPeaks {
        let channelCount = source.channelCount
        var minima = [Float]()
        var maxima = [Float]()
        minima.reserveCapacity(Int(source.reportedFrameCount) / bucketSize + 1)
        maxima.reserveCapacity(minima.count)

        var bucketMin: Float = 0
        var bucketMax: Float = 0
        var inBucket = 0

        var framesRead: Int64 = 0
        try source.forEachChunk(shouldCancel: shouldCancel) { buffer in
            let channels = (0..<channelCount).map { buffer.floatChannelData![$0] }
            for frame in 0..<Int(buffer.frameLength) {
                var low = channels[0][frame]
                var high = low
                for channel in channels.dropFirst() {
                    let value = channel[frame]
                    if value < low { low = value }
                    if value > high { high = value }
                }
                if inBucket == 0 {
                    bucketMin = low
                    bucketMax = high
                } else {
                    if low < bucketMin { bucketMin = low }
                    if high > bucketMax { bucketMax = high }
                }
                inBucket += 1
                if inBucket == bucketSize {
                    minima.append(bucketMin)
                    maxima.append(bucketMax)
                    inBucket = 0
                }
            }
            framesRead += Int64(buffer.frameLength)
            let total = source.reportedFrameCount
            if let progress, total > 0 {
                progress(min(1, Double(framesRead) / Double(total)))
            }
        }
        if inBucket > 0 {
            minima.append(bucketMin)
            maxima.append(bucketMax)
        }

        var levels = [Level(minima: minima, maxima: maxima)]
        while levels[levels.count - 1].count > coarsestBucketLimit {
            levels.append(reduce(levels[levels.count - 1]))
        }
        return WaveformPeaks(sampleRate: source.sampleRate, frameCount: framesRead, levels: levels)
    }

    private static func reduce(_ level: Level) -> Level {
        var minima = [Float]()
        var maxima = [Float]()
        minima.reserveCapacity(level.count / 2)
        maxima.reserveCapacity(level.count / 2)
        var index = 0
        while index < level.count {
            if index + 1 < level.count {
                minima.append(Swift.min(level.minima[index], level.minima[index + 1]))
                maxima.append(Swift.max(level.maxima[index], level.maxima[index + 1]))
                index += 2
            } else {
                minima.append(level.minima[index])
                maxima.append(level.maxima[index])
                index += 1
            }
        }
        return Level(minima: minima, maxima: maxima)
    }

    /// Bucket size in frames of the given level.
    public func bucketSize(ofLevel level: Int) -> Int {
        Self.finestBucketSize << level
    }

    /// Extremum over a frame range, using the level best suited to its width.
    public func extremum(frames: Range<Int64>) -> ClosedRange<Float>? {
        guard !isEmpty, !frames.isEmpty, frames.lowerBound < frameCount else { return nil }
        let width = max(frames.count, 1)
        var level = 0
        while level + 1 < levels.count, bucketSize(ofLevel: level + 1) <= width {
            level += 1
        }
        let size = Int64(bucketSize(ofLevel: level))
        let first = frames.lowerBound / size
        let last = min(frames.upperBound - 1, frameCount - 1) / size
        let data = levels[level]
        let lower = Int(first)
        let upper = Int(min(last, Int64(data.count - 1)))
        guard lower <= upper else { return nil }
        var low = data.minima[lower]
        var high = data.maxima[lower]
        if upper > lower {
            for bucket in lower + 1...upper {
                low = Swift.min(low, data.minima[bucket])
                high = Swift.max(high, data.maxima[bucket])
            }
        }
        return low...high
    }

    /// Extremum over a time range in seconds.
    public func extremum(from start: TimeInterval, to end: TimeInterval) -> ClosedRange<Float>? {
        guard sampleRate > 0 else { return nil }
        let first = Int64((start * sampleRate).rounded(.down))
        let last = Int64((end * sampleRate).rounded(.up))
        return extremum(frames: first..<max(last, first + 1))
    }
}
