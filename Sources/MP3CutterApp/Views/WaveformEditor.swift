import MP3CutterCore
import SwiftUI

/// The waveform with its ruler and overview; shown once a file is open.
struct WaveformEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let timeline = model.timeline
        VStack(spacing: 0) {
            TimeRuler(viewport: model.viewport)
                .padding(.leading, 4)
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !model.isPlaying)) { _ in
                WaveformView(
                    content: WaveformContent(
                        peaks: model.document?.peaks ?? WaveformPeaks(sampleRate: 44100, frameCount: 0, levels: []),
                        viewport: model.viewport,
                        selection: model.state.selection,
                        mode: model.state.mode,
                        timeline: timeline,
                        playhead: model.playhead
                    ),
                    onScrub: { model.scrub(to: $0) },
                    onMarker: { marker, time in
                        switch marker {
                        case .start: model.setSelectionStart(time)
                        case .end: model.setSelectionEnd(time)
                        }
                    },
                    onFadeDuration: { isIn, duration in
                        if isIn {
                            model.setFadeInDuration(duration)
                        } else {
                            model.setFadeOutDuration(duration)
                        }
                    },
                    onScroll: { model.scroll(by: $0) },
                    onZoom: { factor, anchor in model.zoom(by: factor, around: anchor) },
                    onWidthChanged: { model.viewportWidthChanged($0) },
                    onBeginEdit: { model.beginContinuousEdit() },
                    onEndEdit: { model.endContinuousEdit(named: "Выделение") },
                    onDoubleClick: { model.selectAll() }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))

            MinimapView(
                peaks: model.document?.peaks ?? WaveformPeaks(sampleRate: 44100, frameCount: 0, levels: []),
                duration: model.duration,
                viewport: model.viewport,
                onScroll: { model.viewport.scroll(to: $0) }
            )
            .frame(height: 40)
            .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

/// Message shown at the bottom of the window after an export.
struct ToastView: View {
    let toast: AppModel.Toast
    let onDismiss: () -> Void
    let onReveal: (URL) -> Void
    let onOpen: (URL) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: toast.style == .success ? "checkmark.circle.fill" : "info.circle.fill")
                .foregroundStyle(toast.style == .success ? Color.green : Color.accentColor)
            Text(toast.text)
            if let file = toast.files.first {
                Button("Показать в Finder") {
                    onReveal(file)
                }
                if toast.files.count == 1 {
                    Button("Открыть") {
                        onOpen(file)
                    }
                }
            }
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 6, y: 2)
    }
}

/// Shown when no file is open.
struct DropZone: View {
    var isOpening: () -> Void
    var isTargeted: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary)
            Text("Перетащите MP3 сюда")
                .font(.title2.weight(.medium))
            Button("Открыть файл…") {
                isOpening()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("o", modifiers: .command)
            Text("Обрезка без потерь · фейды · удаление фрагмента из середины")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(isTargeted ? Color.accentColor : Color.primary.opacity(0.1), style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [6]))
                .padding(24)
        )
    }
}
