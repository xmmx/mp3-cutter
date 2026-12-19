import AppKit
import Foundation
import MP3CutterCore

/// The stretch of the recording a waveform view shows.
struct Viewport: Equatable {
    /// Time at the left edge, in seconds.
    var start: TimeInterval = 0
    /// Seconds per point.
    var scale: Double = 1
    var duration: TimeInterval = 0
    var width: Double = 1

    /// Most zoomed in: 2000 points per second, one MP3 frame is about 50 points.
    static let closestScale: Double = 0.0005

    var end: TimeInterval { start + scale * width }
    var visibleDuration: Double { scale * width }
    var fittedScale: Double { max(duration, 0.001) / max(width, 1) }
    var isFitted: Bool { scale >= fittedScale * 0.999 }

    func x(for time: TimeInterval) -> Double { (time - start) / scale }
    func time(atX x: Double) -> TimeInterval { start + x * scale }

    mutating func clamp() {
        guard duration > 0, width > 0 else { return }
        scale = min(max(scale, Self.closestScale), fittedScale)
        start = min(max(start, 0), max(0, duration - scale * width))
    }

    mutating func fit() {
        scale = fittedScale
        start = 0
    }

    /// Keeps `anchor` under the same point; `factor` above 1 zooms in.
    mutating func zoom(by factor: Double, around anchor: TimeInterval) {
        let anchorX = x(for: anchor)
        scale /= max(factor, 0.01)
        start = anchor - anchorX * scale
        clamp()
    }

    /// Scrolls so that `time` is at the left edge.
    mutating func scroll(to time: TimeInterval) {
        start = time
        clamp()
    }

    /// Scrolls so that `time` is centred.
    mutating func centre(on time: TimeInterval) {
        start = time - visibleDuration / 2
        clamp()
    }
}

/// Thread-safe cancellation flag handed to the exporter.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@MainActor
@Observable
final class AppModel {
    enum LoadState: Equatable {
        case idle, loading, ready, failed
    }

    enum ExportPhase: Equatable {
        case idle
        case running(Double)
    }

    struct ExportResult: Equatable {
        var files: [URL]
        var method: ExportOutcome.Method
        var notes: [String]
        var elapsed: TimeInterval
    }

    struct Toast: Equatable, Identifiable {
        enum Style: Equatable { case success, info }
        let id = UUID()
        var text: String
        var style: Style = .info
        var files: [URL] = []
    }

    /// An export waiting for the user to confirm replacing a file.
    struct OverwritePrompt {
        var url: URL
        var request: ExportRequest
    }

    private(set) var document: SourceDocument?
    var state = EditState(sourceDuration: 0)
    private(set) var loadState: LoadState = .idle
    private(set) var loadProgress: Double = 0
    var viewport = Viewport()
    var isLooping = false {
        didSet { player.isLooping = isLooping }
    }
    private(set) var exportPhase: ExportPhase = .idle
    private(set) var exportResult: ExportResult?
    var overwritePrompt: OverwritePrompt?
    var toast: Toast?
    var errorMessage: String?
    /// Name of the file the edit will be written to; the user may change it.
    var outputFileName: String = ""
    @ObservationIgnored weak var undoManager: UndoManager?
    /// Brings the window back when a file arrives from Finder and it is closed.
    @ObservationIgnored var showMainWindow: (@MainActor () -> Void)?

    let settings: AppSettings
    let player = PlayerEngine()

    private var loadTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exportFlag: CancelFlag?
    private var editBaseline: EditState?

    init(settings: AppSettings) {
        self.settings = settings
        player.onFinished = { [weak self] in
            self?.toast = nil
        }
        // Files opened from Finder or dropped on the Dock icon arrive via the delegate.
        NotificationCenter.default.addObserver(forName: AppCommands.openFiles, object: nil, queue: .main) { [weak self] note in
            let urls = note.userInfo?["urls"] as? [URL]
            MainActor.assumeIsolated {
                if let url = urls?.first {
                    self?.showMainWindow?()
                    self?.open(url: url)
                }
            }
        }
    }

    // MARK: - Derived state

    var hasDocument: Bool { document != nil }
    var duration: TimeInterval { state.sourceDuration }
    var timeline: OutputTimeline { state.timeline }
    var playRange: TimeRange { state.playRange }
    var isPlaying: Bool { player.status == .playing }
    var isExporting: Bool {
        if case .running = exportPhase { return true }
        return false
    }

    /// Playhead in source time, also while the edited result is playing.
    var playhead: TimeInterval {
        if player.status == .playing, let source = timeline.sourceTime(forOutputTime: player.position) {
            return source
        }
        return state.playhead
    }

    var canSplit: Bool {
        guard let document, document.canCutLosslessly else { return false }
        return state.playhead > 0.1 && state.playhead < duration - 0.1
    }

    /// False when removing the selection would leave no sound at all.
    var canExport: Bool {
        hasDocument && timeline.duration >= EditState.minimumSelection
    }

    var outputURL: URL? {
        guard let source = document?.url else { return nil }
        let folder = OutputNaming.directory(for: source, settings: settings)
        var name = outputFileName.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = OutputNaming.editedFile(for: source, settings: settings).lastPathComponent }
        if (name as NSString).pathExtension.lowercased() != "mp3" { name += ".mp3" }
        return folder.appendingPathComponent(name)
    }

    /// How the edit would be written right now, and why.
    var exportMethod: ExportOutcome.Method? {
        guard let output = outputURL else { return nil }
        return ExportEngine.method(for: makeRequest(destinations: [output], operation: .edit))
    }

    var exportMethodExplanation: String {
        switch exportMethod {
        case .lossless:
            "Без потерь: кадры MP3 копируются как есть, качество не меняется."
        case .reencoded:
            "Перекодирование: включены фейды или кроссфейд, звук обрабатывается заново."
        case nil:
            ""
        }
    }

    // MARK: - Opening

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Открыть MP3"
        panel.allowedContentTypes = [.mp3]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = document?.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    func open(url: URL) {
        loadTask?.cancel()
        exportFlag?.set()
        player.stop()
        document = nil
        exportPhase = .idle
        exportResult = nil
        overwritePrompt = nil
        errorMessage = nil
        state = EditState(sourceDuration: 0)
        viewport = Viewport()
        undoManager?.removeAllActions(withTarget: self)
        loadProgress = 0
        loadState = .loading

        let settings = settings
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let document = try await DocumentLoader.load(url: url) { progress in
                    Task { @MainActor in self.loadProgress = progress }
                }
                try player.load(url: url)
                self.document = document
                state = EditState(
                    sourceDuration: document.duration,
                    fades: FadeSettings(
                        fadeIn: Fade(isEnabled: settings.fadeInEnabled, duration: settings.defaultFadeIn),
                        fadeOut: Fade(isEnabled: settings.fadeOutEnabled, duration: settings.defaultFadeOut),
                        curve: .smooth,
                        crossfadeEnabled: settings.crossfadeEnabled,
                        crossfadeDuration: settings.crossfadeMilliseconds / 1000
                    )
                )
                outputFileName = OutputNaming.editedFile(for: url, settings: settings).lastPathComponent
                viewport.duration = document.duration
                viewport.fit()
                loadState = .ready
            } catch {
                loadState = .failed
                errorMessage = error.localizedDescription
            }
        }
    }

    func viewportWidthChanged(_ width: Double) {
        guard abs(viewport.width - width) > 0.5 else { return }
        let wasFitted = viewport.width <= 0 || viewport.isFitted
        viewport.width = width
        if wasFitted {
            viewport.fit()
        } else {
            viewport.clamp()
        }
    }

    func zoomIn() { viewport.zoom(by: 1.5, around: playhead) }
    func zoomOut() { viewport.zoom(by: 1 / 1.5, around: playhead) }
    func zoomToFit() { viewport.fit() }
    func zoom(by factor: Double, around time: TimeInterval) { viewport.zoom(by: factor, around: time) }
    func scrollToPlayhead() { viewport.centre(on: playhead) }

    /// Scrolls by a number of seconds; positive moves later into the file.
    func scroll(by delta: TimeInterval) {
        viewport.start -= delta
        viewport.clamp()
    }

    /// Scrolls just enough to bring `time` into view.
    func keepVisible(_ time: TimeInterval) {
        if time < viewport.start || time > viewport.end {
            viewport.centre(on: time)
        }
    }

    func handle(_ shortcut: Shortcut) {
        guard hasDocument else { return }
        switch shortcut {
        case .togglePlay: togglePlay()
        case .toggleLoop: isLooping.toggle()
        case .fit: zoomToFit()
        case .markStart: markStartAtPlayhead()
        case .markEnd: markEndAtPlayhead()
        case .zoomIn: zoomIn()
        case .zoomOut: zoomOut()
        case .nudgePlayhead(let delta):
            nudgePlayhead(by: delta)
            keepVisible(playhead)
        case .jumpToStart:
            setPlayhead(0)
            viewport.scroll(to: 0)
        case .jumpToEnd:
            setPlayhead(duration)
            viewport.centre(on: duration)
        case .selectAll: selectAll()
        }
    }

    // MARK: - Editing

    /// Groups the changes until `endContinuousEdit` into a single undo step.
    func beginContinuousEdit() {
        if editBaseline == nil { editBaseline = state }
    }

    func endContinuousEdit(named name: String) {
        guard let baseline = editBaseline else { return }
        editBaseline = nil
        if baseline != state {
            registerUndo(to: baseline, named: name)
        }
    }

    private func performEdit(named name: String, _ change: (inout EditState) -> Void) {
        if editBaseline == nil {
            registerUndo(to: state, named: name)
        }
        change(&state)
        state.normalize()
        player.update(timeline: state.timeline, range: state.playRange)
    }

    private func registerUndo(to snapshot: EditState, named name: String) {
        undoManager?.registerUndo(withTarget: self) { target in
            target.restore(snapshot, named: name)
        }
        undoManager?.setActionName(name)
    }

    private func restore(_ snapshot: EditState, named name: String) {
        registerUndo(to: state, named: name)
        state = snapshot
        player.update(timeline: state.timeline, range: state.playRange)
    }

    func setSelection(_ range: TimeRange) { performEdit(named: "Выделение") { $0.setSelection(range) } }
    func setSelectionStart(_ time: TimeInterval) { performEdit(named: "Начало") { $0.setSelectionStart(time) } }
    func setSelectionEnd(_ time: TimeInterval) { performEdit(named: "Конец") { $0.setSelectionEnd(time) } }
    func selectAll() { performEdit(named: "Выделить всё") { $0.selectAll() } }
    func setMode(_ mode: EditState.Mode) { performEdit(named: "Режим") { $0.mode = mode } }
    func setFadeInEnabled(_ on: Bool) { performEdit(named: "Фейд в начале") { $0.fades.fadeIn.isEnabled = on } }
    func setFadeOutEnabled(_ on: Bool) { performEdit(named: "Фейд в конце") { $0.fades.fadeOut.isEnabled = on } }
    func setFadeInDuration(_ value: TimeInterval) { performEdit(named: "Фейд в начале") { $0.fades.fadeIn.duration = value } }
    func setFadeOutDuration(_ value: TimeInterval) { performEdit(named: "Фейд в конце") { $0.fades.fadeOut.duration = value } }
    func setCurve(_ curve: FadeCurve) { performEdit(named: "Кривая фейда") { $0.fades.curve = curve } }
    func setCrossfadeEnabled(_ on: Bool) { performEdit(named: "Кроссфейд") { $0.fades.crossfadeEnabled = on } }
    func setCrossfadeDuration(_ value: TimeInterval) { performEdit(named: "Кроссфейд") { $0.fades.crossfadeDuration = value } }

    func setPlayhead(_ time: TimeInterval) {
        state.setPlayhead(time)
    }

    /// Moves the playhead while the user drags over the waveform; playback
    /// follows along when it is running.
    func scrub(to time: TimeInterval) {
        state.setPlayhead(time)
        if isPlaying, let output = timeline.outputTime(forSourceTime: state.playhead) {
            try? player.seek(to: output)
        }
    }

    func nudgePlayhead(by delta: TimeInterval) {
        setPlayhead(playhead + delta)
    }

    func markStartAtPlayhead() {
        let marker = playhead
        setSelectionStart(marker)
    }

    func markEndAtPlayhead() {
        let marker = playhead
        setSelectionEnd(marker)
    }

    // MARK: - Playback

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        do {
            try player.play(timeline: state.timeline, range: state.playRange)
        } catch {
            errorMessage = "Не удалось начать воспроизведение: \(error.localizedDescription)"
        }
    }

    func pause() {
        if let source = timeline.sourceTime(forOutputTime: player.position) {
            state.playhead = source
        }
        player.pause()
    }

    func stop() {
        player.stop()
    }

    // MARK: - Export

    private func makeRequest(destinations: [URL], operation: ExportRequest.Operation, overwrite: Bool = false) -> ExportRequest {
        ExportRequest(
            source: document?.url ?? URL(fileURLWithPath: "/"),
            mp3: document?.mp3,
            state: state,
            operation: operation,
            quality: settings.matchSourceQuality ? MP3Quality.matchingSource(document?.mp3) : settings.quality,
            destinations: destinations,
            overwrite: overwrite
        )
    }

    /// Starts the export, asking first when the file already exists. Reachable
    /// from the menu when the export button is not available, so it explains.
    func export() {
        guard hasDocument else {
            toast = Toast(text: "Сначала откройте MP3-файл")
            return
        }
        guard canExport else {
            toast = Toast(text: "В результате не остаётся звука: выделение занимает весь файл")
            return
        }
        guard let output = outputURL, exportPhase == .idle else { return }
        let request = makeRequest(destinations: [output], operation: .edit)
        if FileManager.default.fileExists(atPath: output.path) {
            overwritePrompt = OverwritePrompt(url: output, request: request)
        } else {
            run(request)
        }
    }

    func confirmOverwrite() {
        guard let prompt = overwritePrompt else { return }
        overwritePrompt = nil
        run(makeRequest(destinations: prompt.request.destinations, operation: prompt.request.operation, overwrite: true))
    }

    func cancelOverwrite() {
        overwritePrompt = nil
    }

    func split() {
        guard hasDocument else {
            toast = Toast(text: "Сначала откройте MP3-файл")
            return
        }
        guard canSplit else {
            toast = Toast(text: document?.canCutLosslessly == false
                ? "Этот файл нельзя разделить без потерь"
                : "Поставьте курсор туда, где файл делится на части")
            return
        }
        guard let source = document?.url, exportPhase == .idle else { return }
        let files = OutputNaming.splitFiles(for: source, settings: settings)
        let request = makeRequest(destinations: files, operation: .split(at: state.playhead))
        if files.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            overwritePrompt = OverwritePrompt(url: files[0], request: request)
        } else {
            run(request)
        }
    }

    private func run(_ request: ExportRequest) {
        let flag = CancelFlag()
        exportFlag = flag
        exportResult = nil
        exportPhase = .running(0)
        exportTask = Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await ExportEngine.export(
                    request,
                    progress: { value in
                        Task { @MainActor in
                            if case .running = self.exportPhase { self.exportPhase = .running(value) }
                        }
                    },
                    shouldCancel: { flag.isSet }
                )
                exportPhase = .idle
                exportResult = ExportResult(files: outcome.files, method: outcome.method, notes: outcome.notes, elapsed: outcome.elapsed)
                toast = Toast(
                    text: outcome.files.count > 1 ? "Файл разделён на две части" : "Готово за \(String(format: "%.1f", outcome.elapsed)) с",
                    style: .success,
                    files: outcome.files
                )
                if settings.revealAfterExport, let first = outcome.files.first {
                    NSWorkspace.shared.activateFileViewerSelecting([first])
                }
            } catch CutterError.cancelled {
                exportPhase = .idle
            } catch {
                exportPhase = .idle
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelExport() {
        exportFlag?.set()
    }

    /// Returns once a running export has stopped, so the app can quit without
    /// leaving a half-written file behind.
    func waitForExportToEnd() async {
        await exportTask?.value
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func dismissToast() {
        toast = nil
    }
}
