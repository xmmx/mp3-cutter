import AppKit
import MP3CutterCore

/// Everything the waveform needs to draw itself.
struct WaveformContent: Equatable {
    var peaks: WaveformPeaks
    var viewport: Viewport
    var selection: TimeRange
    var mode: EditState.Mode
    /// The result as it is heard: where the fades sit and along which curve.
    var timeline: OutputTimeline
    var playhead: TimeInterval
}

/// The waveform with its markers. Everything is a layer of its own, so moving
/// a marker or the playhead never repaints the waveform.
final class WaveformCanvasView: NSView {
    enum Marker {
        case start, end
    }

    var onScrub: ((TimeInterval) -> Void)?
    var onMarker: ((Marker, TimeInterval) -> Void)?
    /// `true` for the fade in; the value is the new duration.
    var onFadeDuration: ((Bool, TimeInterval) -> Void)?
    var onScroll: ((TimeInterval) -> Void)?
    /// Zoom factor (above 1 zooms in) and the time to keep under the pointer.
    var onZoom: ((Double, TimeInterval) -> Void)?
    var onWidthChanged: ((Double) -> Void)?
    var onBeginEdit: (() -> Void)?
    var onEndEdit: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private enum Target {
        case start, end, fadeIn, fadeOut, scrub
    }

    private static let topBand: CGFloat = 18
    private static let bottomInset: CGFloat = 4
    private static let knobDiameter: CGFloat = 12
    private static let gripSize = NSSize(width: 10, height: 22)

    private var content: WaveformContent?
    private var target: Target?
    private var trackingArea: NSTrackingArea?
    nonisolated(unsafe) private var observers: [Any] = []

    private let waveformLayer = CALayer()
    private let dimStart = CALayer()
    private let dimEnd = CALayer()
    private let removedTint = CALayer()
    private let fadeInShape = CAShapeLayer()
    private let fadeOutShape = CAShapeLayer()
    private let startLine = CALayer()
    private let endLine = CALayer()
    private let startGrip = CAShapeLayer()
    private let endGrip = CAShapeLayer()
    private let fadeInKnob = CAShapeLayer()
    private let fadeOutKnob = CAShapeLayer()
    private let playheadLine = CALayer()
    private let playheadCap = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        let layers: [CALayer] = [waveformLayer, dimStart, dimEnd, removedTint, fadeInShape, fadeOutShape, startLine, endLine,
                                 startGrip, endGrip, fadeInKnob, fadeOutKnob, playheadLine, playheadCap]
        for sublayer in layers {
            layer?.addSublayer(sublayer)
        }
        for shape in [fadeInShape, fadeOutShape, startGrip, endGrip, fadeInKnob, fadeOutKnob, playheadCap] {
            shape.lineJoin = .round
        }
        startLine.cornerRadius = 1
        endLine.cornerRadius = 1
        playheadLine.cornerRadius = 0.75

        let center = DistributedNotificationCenter.default()
        for name in ["AppleAquaColorVariantChangedNotification", "AppleInterfaceThemeChangedNotification"] {
            observers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restyle() }
            })
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    override var isOpaque: Bool { false }

    /// Width last reported to the model.
    private var reportedWidth: Double = 0
    /// Size the layers were laid out for.
    private var laidOutSize: NSSize = .zero

    override func layout() {
        super.layout()
        // SwiftUI resizes the view after `updateNSView` has run, so a size
        // change arrives here: the layers, and the wave's height, follow.
        if laidOutSize != bounds.size {
            redrawWaveform()
            relayout()
            laidOutSize = bounds.size
        }
        let width = Double(bounds.width)
        guard abs(width - reportedWidth) > 0.5 else { return }
        reportedWidth = width
        // Changing observable state inside a layout pass would make SwiftUI
        // lay out again at once, so report on the next turn of the run loop.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onWidthChanged?(Double(self.bounds.width))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Updating

    func update(_ content: WaveformContent) {
        let previous = self.content
        self.content = content
        if previous?.peaks != content.peaks || previous?.viewport != content.viewport {
            redrawWaveform()
        }
        relayout()
        laidOutSize = bounds.size
    }

    private func restyle() {
        redrawWaveform()
        relayout()
    }

    /// A dynamic colour turned into concrete values for the current appearance,
    /// which layers need.
    private func resolve(_ color: NSColor) -> NSColor {
        var resolved = color
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.deviceRGB) ?? color
        }
        return resolved
    }

    private var accent: NSColor { resolve(.controlAccentColor) }
    private var canvasBackground: NSColor { resolve(.windowBackgroundColor) }
    private var ink: NSColor { accent.isLight ? resolve(.textColor) : accent }

    /// Vertical extent of the waveform itself, excluding the band for knobs.
    private var waveRect: NSRect {
        NSRect(x: 0, y: Self.bottomInset, width: bounds.width, height: max(bounds.height - Self.topBand - Self.bottomInset, 1))
    }

    private func redrawWaveform() {
        guard let content, bounds.width > 1, bounds.height > 1 else { return }
        let backing = window?.backingScaleFactor ?? 2
        let rect = waveRect
        let halfHeight = Double(rect.height) / 2 - 2
        let middle = Double(rect.midY)
        guard let context = CGContext(
            data: nil, width: Int(Double(bounds.width) * backing), height: Int(Double(bounds.height) * backing),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.scaleBy(x: backing, y: backing)

        // Quiet recordings are boosted so their shape stays readable.
        let gain = min(1 / Double(max(content.peaks.peak, 0.05)), 2.5)
        let column = 0.5
        let path = CGMutablePath()
        var x = 0.0
        while x < Double(rect.width) {
            let from = content.viewport.time(atX: x)
            if let extent = content.peaks.extremum(from: from, to: content.viewport.time(atX: x + column)) {
                let low = middle + Double(min(extent.lowerBound, 0)) * gain * halfHeight
                let high = middle + Double(max(extent.upperBound, 0)) * gain * halfHeight
                path.addRect(CGRect(x: x, y: low, width: column, height: max(high - low, 0.5)))
            }
            x += column
        }
        context.setFillColor(accent.withAlphaComponent(0.92).cgColor)
        context.addPath(path)
        context.fillPath()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        waveformLayer.frame = bounds
        waveformLayer.contents = context.makeImage()
        CATransaction.commit()
    }

    private func relayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let content else { return }
        let viewport = content.viewport
        let width = bounds.width
        let height = bounds.height
        let wave = waveRect
        let selection = content.selection
        func x(_ time: TimeInterval) -> CGFloat { viewport.x(for: time) }
        let start = min(max(x(selection.start), 0), width)
        let end = min(max(x(selection.end), 0), width)

        // What does not reach the file is shaded the way the fade areas are:
        // outside the selection when it is kept, the selection when it is removed.
        let keeping = content.mode == .keepSelection
        let cut = resolve(.controlAccentColor).withAlphaComponent(0.3).cgColor
        dimStart.isHidden = !keeping
        dimEnd.isHidden = !keeping
        dimStart.backgroundColor = cut
        dimEnd.backgroundColor = cut
        dimStart.frame = NSRect(x: 0, y: 0, width: start, height: height)
        dimEnd.frame = NSRect(x: end, y: 0, width: width - end, height: height)

        removedTint.isHidden = keeping
        removedTint.backgroundColor = cut
        removedTint.frame = NSRect(x: start, y: 0, width: end - start, height: height)

        // Fade wedges: the corner each fade cuts off, along the curve that is heard.
        let timeline = content.timeline
        let fadeIn = fadeInDuration > 0 ? fadeWedge(in: timeline, over: 0..<fadeInDuration, wave: wave, x: x) : nil
        fadeInShape.isHidden = fadeIn == nil
        if let fadeIn {
            fadeInShape.path = fadeIn
            fadeInShape.fillColor = cut
        }
        let fadeOut = fadeOutDuration > 0
            ? fadeWedge(in: timeline, over: (timeline.duration - fadeOutDuration)..<timeline.duration, wave: wave, x: x)
            : nil
        fadeOutShape.isHidden = fadeOut == nil
        if let fadeOut {
            fadeOutShape.path = fadeOut
            fadeOutShape.fillColor = cut
        }
        placeKnob(fadeInKnob, atX: x(fadeInEndTime), hidden: fadeIn == nil)
        placeKnob(fadeOutKnob, atX: x(fadeOutStartTime), hidden: fadeOut == nil)

        // Selection markers: a full-height line with a grip at the top.
        placeMarker(line: startLine, grip: startGrip, atX: start)
        placeMarker(line: endLine, grip: endGrip, atX: end)

        // Playhead.
        let playheadX = min(max(x(content.playhead), 0), width)
        playheadLine.backgroundColor = ink.cgColor
        playheadLine.frame = NSRect(x: playheadX - 0.75, y: 0, width: 1.5, height: height)
        playheadCap.fillColor = ink.cgColor
        let capX = min(max(playheadX, 6), width - 6)
        playheadCap.frame = NSRect(x: capX - 6, y: height - 12, width: 12, height: 12)
        if playheadCap.path == nil {
            let cap = CGMutablePath()
            cap.move(to: CGPoint(x: 0.5, y: 12))
            cap.addLine(to: CGPoint(x: 11.5, y: 12))
            cap.addLine(to: CGPoint(x: 6, y: 1))
            cap.closeSubpath()
            playheadCap.path = cap
        }
    }

    private func placeKnob(_ knob: CAShapeLayer, atX x: CGFloat, hidden: Bool) {
        knob.isHidden = hidden
        guard !hidden else { return }
        let diameter = Self.knobDiameter
        let centerY = bounds.height - Self.topBand / 2
        let knobX = min(max(x, diameter / 2), bounds.width - diameter / 2)
        knob.frame = NSRect(x: knobX - diameter / 2, y: centerY - diameter / 2, width: diameter, height: diameter)
        knob.path = CGPath(ellipseIn: NSRect(x: 1, y: 1, width: diameter - 2, height: diameter - 2), transform: nil)
        knob.fillColor = canvasBackground.cgColor
        knob.strokeColor = accent.cgColor
        knob.lineWidth = 2
    }

    private func placeMarker(line: CALayer, grip: CAShapeLayer, atX x: CGFloat) {
        line.backgroundColor = accent.cgColor
        line.frame = NSRect(x: x - 1, y: 0, width: 2, height: bounds.height)
        let size = Self.gripSize
        grip.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
        let gripX = min(max(x, size.width / 2), bounds.width - size.width / 2)
        grip.position = CGPoint(x: gripX, y: bounds.height - size.height / 2 - 1)
        grip.path = CGPath(roundedRect: NSRect(origin: .zero, size: size), cornerWidth: 4, cornerHeight: 4, transform: nil)
        grip.fillColor = accent.cgColor
    }

    // MARK: - Fades

    private var fadeInDuration: TimeInterval {
        let fade = content?.timeline.fadeIn ?? .off
        return fade.isEnabled ? fade.duration : 0
    }

    private var fadeOutDuration: TimeInterval {
        let fade = content?.timeline.fadeOut ?? .off
        return fade.isEnabled ? fade.duration : 0
    }

    /// Source time at which the fade in has restored the volume, and at which
    /// the fade out starts taking it away: where their knobs sit.
    private var fadeInEndTime: TimeInterval {
        content?.timeline.sourceTime(forOutputTime: fadeInDuration) ?? 0
    }

    private var fadeOutStartTime: TimeInterval {
        guard let timeline = content?.timeline else { return 0 }
        return timeline.sourceTime(forOutputTime: timeline.duration - fadeOutDuration) ?? timeline.duration
    }

    /// The corner a fade cuts off: the volume it takes away is the area above
    /// its gain curve, over the output times `over`. A fade that crosses a
    /// splice is drawn on both sides of it.
    private func fadeWedge(
        in timeline: OutputTimeline, over output: Range<TimeInterval>, wave: NSRect, x: (TimeInterval) -> CGFloat
    ) -> CGPath? {
        let visible = (content?.viewport.start ?? 0)..<(content?.viewport.end ?? 0)
        let path = CGMutablePath()
        var isEmpty = true
        for segment in timeline.segments {
            // In source time, and only the part that is on screen: the curve is sampled by width.
            let first = max(output.lowerBound, segment.outputStart, segment.outputStart + visible.lowerBound - segment.source.start)
            let last = min(output.upperBound, segment.outputEnd, segment.outputStart + visible.upperBound - segment.source.start)
            guard first < last else { continue }
            func source(_ time: TimeInterval) -> TimeInterval { segment.source.start + time - segment.outputStart }
            func point(at time: TimeInterval) -> CGPoint {
                CGPoint(x: x(source(time)), y: wave.minY + CGFloat(timeline.fadeGain(at: time)) * wave.height)
            }
            let steps = max(1, min(Int(x(source(last)) - x(source(first))), 300))
            path.move(to: point(at: first))
            for step in 1...steps {
                path.addLine(to: point(at: first + (last - first) * Double(step) / Double(steps)))
            }
            path.addLine(to: CGPoint(x: x(source(last)), y: wave.maxY))
            path.addLine(to: CGPoint(x: x(source(first)), y: wave.maxY))
            path.closeSubpath()
            isEmpty = false
        }
        return isEmpty ? nil : path
    }

    /// Output time heard at `time`; over removed audio, that of the nearest
    /// end of what is still played.
    private func outputTime(near time: TimeInterval) -> TimeInterval? {
        guard let timeline = content?.timeline else { return nil }
        if let output = timeline.outputTime(forSourceTime: time) { return output }
        var nearest: (distance: TimeInterval, output: TimeInterval)?
        for segment in timeline.segments {
            let bound = time < segment.source.start ? segment.source.start : segment.source.end
            let candidate = (abs(bound - time), segment.outputStart + bound - segment.source.start)
            if nearest.map({ candidate.0 < $0.distance }) ?? true { nearest = candidate }
        }
        return nearest?.output
    }

    private func x(_ time: TimeInterval) -> CGFloat {
        content.map { $0.viewport.x(for: time) } ?? 0
    }

    private func time(atX x: CGFloat) -> TimeInterval {
        guard let content else { return 0 }
        return min(max(content.viewport.time(atX: Double(x)), 0), content.viewport.duration)
    }

    /// What the pointer is over. The fade knobs live in the top band and the
    /// markers run the full height, so when a zoomed-out view puts a knob on a
    /// marker both stay reachable: the band belongs to the knob, the line
    /// below it to the marker.
    private func target(at point: CGPoint) -> Target? {
        guard let content else { return nil }
        let selection = content.selection
        func knob() -> Target? {
            if fadeInDuration > 0, abs(point.x - self.x(fadeInEndTime)) <= 10 { return .fadeIn }
            if fadeOutDuration > 0, abs(point.x - self.x(fadeOutStartTime)) <= 10 { return .fadeOut }
            return nil
        }
        if point.y > bounds.height - Self.topBand, let knob = knob() { return knob }
        if abs(point.x - self.x(selection.start)) <= 7 { return .start }
        if abs(point.x - self.x(selection.end)) <= 7 { return .end }
        return knob()
    }

    /// A click on an inactive window drags the marker right away instead of
    /// only bringing the window forward.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        guard content != nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        // Command-drag moves the start marker, Shift-drag the end marker.
        if let hit = target(at: point) {
            target = hit
        } else if event.modifierFlags.contains(.command) {
            target = .start
        } else if event.modifierFlags.contains(.shift) {
            target = .end
        } else {
            target = .scrub
        }
        if target != .scrub { onBeginEdit?() }
        drag(toX: point.x)
    }

    /// Follows the pointer: the fade length is whatever brings its end to it.
    private func drag(toX pointX: CGFloat) {
        guard let target else { return }
        let time = time(atX: pointX)
        switch target {
        case .scrub:
            onScrub?(time)
        case .start:
            onMarker?(.start, time)
        case .end:
            onMarker?(.end, time)
        case .fadeIn:
            if let output = outputTime(near: time) { onFadeDuration?(true, output) }
        case .fadeOut:
            if let output = outputTime(near: time) { onFadeDuration?(false, (content?.timeline.duration ?? 0) - output) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        drag(toX: point.x)
    }

    override func mouseUp(with event: NSEvent) {
        if target != .scrub, target != nil { onEndEdit?() }
        target = nil
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if target(at: point) != nil {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let time = time(atX: point.x)
        if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command) {
            let factor = event.scrollingDeltaY >= 0 ? 1.15 : 1 / 1.15
            onZoom?(factor, time)
        } else if let scale = content?.viewport.scale {
            // Trackpads report horizontal swipes as deltaX, wheels as deltaY.
            onScroll?((event.scrollingDeltaX + event.scrollingDeltaY) * scale)
        }
    }

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onZoom?(1 + event.magnification, time(atX: point.x))
    }
}

private extension NSColor {
    /// True when the colour is light enough to need dark ink next to it.
    var isLight: Bool {
        guard let color = usingColorSpace(.deviceRGB) else { return false }
        return 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent > 0.62
    }
}
