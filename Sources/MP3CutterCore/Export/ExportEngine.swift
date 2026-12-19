import Foundation

public struct ExportRequest: Sendable {
    public enum Operation: Sendable, Equatable {
        /// Apply the edit: trim or remove the selection, with fades.
        case edit
        /// Cut the file at a position into two parts; fades do not apply.
        case split(at: TimeInterval)
    }

    public var source: URL
    /// Frame index of the source; nil leaves only the re-encode path.
    public var mp3: MP3Info?
    public var state: EditState
    public var operation: Operation
    public var quality: MP3Quality
    /// One file, or two for a split.
    public var destinations: [URL]
    public var overwrite: Bool

    public init(
        source: URL,
        mp3: MP3Info?,
        state: EditState,
        operation: Operation = .edit,
        quality: MP3Quality = .recommended,
        destinations: [URL],
        overwrite: Bool = false
    ) {
        self.source = source
        self.mp3 = mp3
        self.state = state
        self.operation = operation
        self.quality = quality
        self.destinations = destinations
        self.overwrite = overwrite
    }
}

public struct ExportOutcome: Sendable {
    public enum Method: Sendable, Equatable {
        case lossless
        case reencoded
    }

    public let files: [URL]
    public let method: Method
    /// Human-readable remarks, e.g. a splice that leaves a short pause.
    public let notes: [String]
    public let elapsed: TimeInterval
}

/// Writes the edited result to disk: by copying MP3 frames when nothing has to
/// be re-encoded, otherwise by decoding, applying fades and encoding with LAME.
public enum ExportEngine {
    /// How the request will be written, before doing any work.
    public static func method(for request: ExportRequest) -> ExportOutcome.Method {
        guard request.mp3 != nil else { return .reencoded }
        switch request.operation {
        case .split:
            return .lossless
        case .edit:
            return request.state.fades.hasFades || request.state.hasCrossfade ? .reencoded : .lossless
        }
    }

    public static func export(
        _ request: ExportRequest,
        progress: @escaping @Sendable (Double) -> Void = { _ in },
        shouldCancel: @escaping @Sendable () -> Bool = { false }
    ) async throws -> ExportOutcome {
        let queue = DispatchQueue(label: "mp3cutter.export", qos: .userInitiated)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try perform(request, progress: progress, shouldCancel: shouldCancel))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func perform(
        _ request: ExportRequest,
        progress: @escaping @Sendable (Double) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws -> ExportOutcome {
        let started = Date()
        let method = method(for: request)
        guard let destination = request.destinations.first else {
            throw CutterError.writeFailed("не указан файл результата")
        }
        try checkDestinations(request)

        var notes = [String]()
        var files = [URL]()

        switch request.operation {
        case .split(let position):
            guard let mp3 = request.mp3 else {
                throw CutterError.unsupportedFormat("файл нельзя разделить без потерь")
            }
            let index = mp3.stream
            // The first part ends exactly at the position; the stream runs on
            // for at least the decoder latency and hides that as padding.
            let end = mp3.frameEnd(atDecodedTime: position)
            let cut = end.frame
            guard cut > 0, cut < index.frameCount else {
                throw CutterError.writeFailed("курсор должен находиться внутри файла")
            }
            guard request.destinations.count >= 2 else {
                throw CutterError.writeFailed("для разделения нужны два файла")
            }
            // The second part starts inside the frame the position falls in:
            // pre-roll and the start of that frame are hidden as delay.
            let tailStart = mp3.frameContaining(position)
            let head = try LosslessCutter.render(index: index, keeping: [0..<cut], encoderPadding: end.padding) { try HeaderTemplateFactory.make(for: index) }
            let tail = try LosslessCutter.render(
                index: index,
                keeping: [tailStart.frame..<index.frameCount],
                leadingSkip: tailStart.skip,
                encoderPadding: index.vbrHeader?.encoderPadding ?? 0
            ) { try HeaderTemplateFactory.make(for: index) }
            try write(head.data, to: request.destinations[0])
            try write(tail.data, to: request.destinations[1])
            files = Array(request.destinations.prefix(2))
            notes += boundaryNotes(head) + boundaryNotes(tail)

        case .edit:
            // Removing the whole file leaves nothing worth writing (the last
            // frame may still be there, holding only padding).
            guard request.state.timeline.duration >= EditState.minimumSelection else {
                throw CutterError.writeFailed("в результате не остаётся звука: выделение занимает весь файл")
            }
            switch method {
            case .lossless:
                guard let mp3 = request.mp3 else { throw CutterError.unsupportedFormat("файл нельзя обрезать без потерь") }
                let index = mp3.stream
                let selection = request.state.selection
                var pieces: [Range<Int>]
                var leadingSkip = 0
                var padding = 0
                switch request.state.mode {
                case .keepSelection:
                    let start = mp3.frameContaining(selection.start)
                    let end = mp3.frameEnd(atDecodedTime: selection.end)
                    pieces = [start.frame..<end.frame]
                    leadingSkip = start.skip
                    padding = end.padding
                case .removeSelection:
                    // Both cuts land on frame boundaries away from the selection,
                    // so a little more than asked is taken out, never less.
                    pieces = [
                        0..<mp3.wholeFrames(before: selection.start),
                        mp3.frameIndex(atOrAfter: selection.end)..<index.frameCount,
                    ]
                    padding = index.vbrHeader?.encoderPadding ?? 0
                }
                let result = try LosslessCutter.render(index: index, keeping: pieces, leadingSkip: leadingSkip, encoderPadding: padding) { try HeaderTemplateFactory.make(for: index) }
                try write(result.data, to: destination)
                files = [destination]
                notes += boundaryNotes(result)

            case .reencoded:
                let source = try AudioSource(url: request.source)
                let timeline = request.state.timeline
                guard timeline.duration > 0 else {
                    throw CutterError.writeFailed("выделение слишком короткое")
                }
                try reencode(
                    timeline: timeline,
                    source: source,
                    quality: request.quality,
                    leadingTag: request.mp3.map { $0.stream.id3v2Length } ?? 0,
                    to: destination,
                    progress: progress,
                    shouldCancel: shouldCancel
                )
                files = [destination]
            }
        }

        progress(1)
        return ExportOutcome(files: files, method: method, notes: notes, elapsed: Date().timeIntervalSince(started))
    }

    private static func checkDestinations(_ request: ExportRequest) throws {
        for url in request.destinations {
            let sameFile = url.standardizedFileURL.path == request.source.standardizedFileURL.path
            if sameFile {
                throw CutterError.writeFailed("исходный файл не может быть перезаписан")
            }
            if !request.overwrite, FileManager.default.fileExists(atPath: url.path) {
                throw CutterError.fileExists(url)
            }
        }
    }

    private static func write(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw CutterError.writeFailed(error.localizedDescription)
        }
    }

    private static func reencode(
        timeline: OutputTimeline,
        source: AudioSource,
        quality: MP3Quality,
        leadingTag: Int,
        to url: URL,
        progress: @escaping @Sendable (Double) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws {
        let encoder = try LameEncoder(sampleRate: Int(source.sampleRate), channels: source.channelCount, quality: quality)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".mp3cutter-\(UUID().uuidString).tmp")
        defer {
            try? FileManager.default.removeItem(at: temporary)
        }

        FileManager.default.createFile(atPath: temporary.path, contents: nil)
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            if leadingTag > 0 {
                try handle.write(contentsOf: source.url.dataPrefix(leadingTag))
            }
            let total = max(1, PcmProcessor.frameLimit(timeline, source: source))
            var done: Int64 = 0
            try PcmProcessor.stream(timeline: timeline, source: source, shouldCancel: shouldCancel) { buffer in
                let frames = Int(buffer.frameLength)
                guard frames > 0 else { return }
                let left = UnsafePointer(buffer.floatChannelData![0])
                let right: UnsafePointer<Float>? = source.channelCount > 1 ? UnsafePointer(buffer.floatChannelData![1]) : nil
                let bytes = try encoder.encode(left: left, right: right, frames: frames)
                if !bytes.isEmpty {
                    try handle.write(contentsOf: Data(bytes))
                }
                done += Int64(frames)
                progress(Double(done) / Double(total))
            }
            let tail = try encoder.flush()
            let header = try encoder.headerFrame()
            if !tail.isEmpty {
                try handle.write(contentsOf: Data(tail))
            }
            try handle.close()

            // LAME starts the stream with a blank placeholder; put the real header there.
            let fixup = try FileHandle(forWritingTo: temporary)
            do {
                try fixup.seek(toOffset: UInt64(leadingTag))
                try fixup.write(contentsOf: Data(header))
                try fixup.close()
            } catch {
                try? fixup.close()
                throw error
            }
        } catch {
            try? handle.close()
            throw error
        }

        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        } catch {
            throw CutterError.writeFailed(error.localizedDescription)
        }
    }

    private static func boundaryNotes(_ result: LosslessCutter.Result) -> [String] {
        result.warnings.map { warning in
            switch warning {
            case .silenceAtStart(let milliseconds):
                "Начало звучит с паузы примерно \(milliseconds) мс: перед ним слишком мало кадров для чистого старта"
            case .silenceAtSplice(let milliseconds):
                "На стыке звук прерывается на \(milliseconds) мс — один кадр MP3 заменён тишиной, чтобы не было щелчка. С кроссфейдом стык будет чистым."
            }
        }
    }
}

private extension URL {
    func dataPrefix(_ length: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: self) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: length)) ?? Data()
    }
}
