import AppKit
import MP3CutterCore

/// Writes the window to a PNG and quits, so the interface can be checked from
/// a script without a screen or a person:
///
///     MP3CUTTER_SNAPSHOT=/tmp/shot.png MP3CUTTER_APPEARANCE=light \
///         MP3CUTTER_SCENE=fades open -W -a "MP3 Cutter.app" song.mp3
///
/// Scenes: none, `readme`, `readme-remove`, `remove`, `remove-fades`, `zoom`,
/// `playing` (which plays aloud), and `curve-<curve>` for a fade curve's name.
/// Inert unless `MP3CUTTER_SNAPSHOT` is set.
@MainActor
enum Snapshot {
    private static let pathKey = "MP3CUTTER_SNAPSHOT"

    /// Prepares the window once the file is in, then writes it and quits.
    static func run(model: AppModel) {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment[pathKey] else { return }
        let appearance: NSAppearance.Name = environment["MP3CUTTER_APPEARANCE"] == "light" ? .aqua : .darkAqua
        let scene = environment["MP3CUTTER_SCENE"] ?? ""

        Task { @MainActor in
            // The file arrives from LaunchServices right after launch.
            try? await Task.sleep(for: .milliseconds(600))
            for _ in 0..<100 where model.document == nil || model.loadState == .loading {
                try? await Task.sleep(for: .milliseconds(200))
            }
            // Until the waveform has reported its width, zooming is clamped to the
            // size of a view that does not exist yet.
            for _ in 0..<50 where model.viewport.width <= 10 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(200))
            apply(scene, to: model)
            NSApp.appearance = NSAppearance(named: appearance)
            // "playing" really plays, so it is caught soon after the start.
            try? await Task.sleep(for: .milliseconds(scene == "playing" ? 450 : 1200))
            write(to: path)
            NSApp.terminate(nil)
        }
    }

    private static func apply(_ scene: String, to model: AppModel) {
        let duration = model.duration
        switch scene {
        case let name where name.hasPrefix("curve-"):
            // Zoomed in on the fade in, so the shape of the curve is plain to see.
            model.setCurve(FadeCurve(rawValue: String(name.dropFirst("curve-".count))) ?? .smooth)
            model.setFadeInEnabled(true)
            model.setFadeOutEnabled(true)
            model.setFadeInDuration(15)
            model.setFadeOutDuration(15)
            model.setSelection(TimeRange(start: duration * 0.2, end: duration * 0.7))
            model.zoom(by: 5, around: duration * 0.2 + 7.5)
        case "remove-fades":
            // Fades then sit at the start and the end of what remains.
            model.setSelection(TimeRange(start: duration * 0.3, end: duration * 0.45))
            model.setMode(.removeSelection)
            model.setFadeInEnabled(true)
            model.setFadeOutEnabled(true)
            model.setFadeInDuration(15)
            model.setFadeOutDuration(18)
        case "remove":
            model.setSelection(TimeRange(start: duration * 0.3, end: duration * 0.45))
            model.setMode(.removeSelection)
            model.setPlayhead(duration * 0.6)
        case "readme":
            // The pictures for the documentation.
            model.setCurve(.smooth)
            model.setFadeInEnabled(true)
            model.setFadeOutEnabled(true)
            model.setFadeInDuration(12)
            model.setFadeOutDuration(14)
            model.setSelection(TimeRange(start: duration * 0.085, end: duration * 0.885))
            model.setPlayhead(duration * 0.4)
        case "readme-remove":
            model.setFadeInEnabled(false)
            model.setFadeOutEnabled(false)
            model.setSelection(TimeRange(start: duration * 0.565, end: duration * 0.625))
            model.setMode(.removeSelection)
            model.setPlayhead(duration * 0.58)
        case "playing":
            // A quiet stretch of the test file, so the check stays inaudible.
            model.setPlayhead(duration * 0.56)
            model.play()
        case "zoom":
            model.setPlayhead(duration * 0.5)
            model.zoom(by: 60, around: duration * 0.5)
            model.markStartAtPlayhead()
            model.nudgePlayhead(by: 2)
            model.markEndAtPlayhead()
        default:
            break
        }
    }

    private static func write(to path: String) {
        guard
            let window: NSWindow = (NSApp.windows.first { ($0.contentView?.frame.width ?? 0) > 400 }),
            let frameView = window.contentView?.superview,
            let root = frameView.layer
        else { return }
        window.layoutIfNeeded()
        frameView.layoutSubtreeIfNeeded()
        // Controls drawn by AppKit, the switches, only take their state to their
        // layers when the window is displayed, which does not happen by itself
        // for a window nobody looks at.
        window.display()
        // The layer tree, rendered the way the window server would: shape
        // layers included, which view-based capturing leaves out.
        let scale = window.backingScaleFactor
        let size = frameView.bounds.size
        guard let context = CGContext(
            data: nil,
            width: Int(size.width * scale),
            height: Int(size.height * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.scaleBy(x: scale, y: scale)
        root.render(in: context)
        guard let image = context.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: path))
    }
}
