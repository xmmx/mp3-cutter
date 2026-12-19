import AppKit
import MP3CutterCore
import SwiftUI

struct WaveformView: NSViewRepresentable {
    let content: WaveformContent
    let onScrub: (TimeInterval) -> Void
    let onMarker: (WaveformCanvasView.Marker, TimeInterval) -> Void
    let onFadeDuration: (Bool, TimeInterval) -> Void
    let onScroll: (TimeInterval) -> Void
    let onZoom: (Double, TimeInterval) -> Void
    let onWidthChanged: (Double) -> Void
    let onBeginEdit: () -> Void
    let onEndEdit: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> WaveformCanvasView {
        let view = WaveformCanvasView()
        connect(view)
        return view
    }

    func updateNSView(_ view: WaveformCanvasView, context: Context) {
        connect(view)
        view.update(content)
    }

    private func connect(_ view: WaveformCanvasView) {
        view.onScrub = onScrub
        view.onMarker = onMarker
        view.onFadeDuration = onFadeDuration
        view.onScroll = onScroll
        view.onZoom = onZoom
        view.onWidthChanged = onWidthChanged
        view.onBeginEdit = onBeginEdit
        view.onEndEdit = onEndEdit
        view.onDoubleClick = onDoubleClick
    }
}

/// Time scale above the waveform.
struct TimeRuler: View {
    let viewport: Viewport

    private static let steps: [TimeInterval] = [
        0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600,
    ]

    /// Label interval that keeps labels at least 90 points apart.
    static func step(forScale scale: Double) -> TimeInterval {
        steps.first { $0 / scale >= 90 } ?? steps[steps.count - 1]
    }

    var body: some View {
        Canvas { context, size in
            let step = Self.step(forScale: viewport.scale)
            let minor = step / 5
            let first = Int((viewport.start / minor).rounded(.up))
            let last = Int((viewport.end / minor).rounded(.down))
            var ticks = Path()
            var labels: [(CGPoint, String)] = []
            for index in first...max(last, first) {
                let time = Double(index) * minor
                let x = viewport.x(for: time)
                guard x >= -1, x <= size.width + 1 else { continue }
                let major = index % 5 == 0
                ticks.move(to: CGPoint(x: x, y: size.height))
                ticks.addLine(to: CGPoint(x: x, y: size.height - (major ? 7 : 3.5)))
                if major {
                    labels.append((CGPoint(x: x + 4, y: 1), TimeFormatting.tick(time, step: step)))
                }
            }
            context.stroke(ticks, with: .color(.secondary.opacity(0.55)), lineWidth: 1)
            for (point, text) in labels {
                context.draw(Text(text).font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary), at: point, anchor: .topLeading)
            }
        }
        .frame(height: 18)
    }
}

/// The whole recording at a glance, with the visible stretch outlined.
/// Dragging it scrolls the waveform.
struct MinimapView: View {
    let peaks: WaveformPeaks
    let duration: TimeInterval
    let viewport: Viewport
    let onScroll: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Canvas { context, _ in
                let gain = min(1 / Double(max(peaks.peak, 0.05)), 2.5)
                let half = Double(size.height) / 2 - 1
                var path = Path()
                var x = 0.0
                while x < Double(size.width) {
                    let from = x / Double(size.width) * duration
                    let to = (x + 1) / Double(size.width) * duration
                    if let extent = peaks.extremum(from: from, to: to) {
                        let low = Double(min(extent.lowerBound, 0)) * gain * half
                        let high = Double(max(extent.upperBound, 0)) * gain * half
                        path.addRect(CGRect(x: x, y: Double(size.height) / 2 - high, width: 1, height: max(high - low, 0.5)))
                    }
                    x += 1
                }
                context.fill(path, with: .color(.accentColor.opacity(0.5)))

                let left = viewport.start / max(duration, 0.001) * Double(size.width)
                let right = viewport.end / max(duration, 0.001) * Double(size.width)
                let window = CGRect(x: left, y: 0, width: max(right - left, 5), height: Double(size.height))
                context.fill(Path(roundedRect: window, cornerRadius: 3), with: .color(.primary.opacity(0.07)))
                context.stroke(Path(roundedRect: window, cornerRadius: 3), with: .color(.primary.opacity(0.45)), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    let centre = Double(value.location.x / max(size.width, 1)) * duration
                    onScroll(centre - viewport.visibleDuration / 2)
                }
            )
        }
    }
}
