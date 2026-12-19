import SwiftUI

/// Buttons for playback, the playhead clock and zoom.
struct TransportBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 12) {
            Button {
                model.stop()
                model.setPlayhead(0)
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .accessibilityLabel("К началу")
            .help("К началу (⌘←)")

            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .accessibilityLabel(model.isPlaying ? "Пауза" : "Воспроизвести результат")
            .help("Воспроизвести результат (Пробел)")
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Toggle(isOn: $model.isLooping) {
                Image(systemName: "repeat")
            }
            .toggleStyle(.button)
            .accessibilityLabel("Повторять воспроизведение")
            .help("Повторять воспроизведение (L)")

            TimelineView(.animation(minimumInterval: 1 / 30, paused: !model.isPlaying)) { _ in
                Text(TimeFormatting.stamp(model.playhead))
                    .font(.system(.title3, design: .monospaced).weight(.medium))
                    .contentTransition(.numericText())
            }
            Text("/ \(TimeFormatting.short(model.duration))")
                .foregroundStyle(.secondary)
                .font(.system(.title3, design: .monospaced))

            Spacer()

            Text("Выделено \(TimeFormatting.stamp(model.state.selection.duration))")
                .foregroundStyle(.secondary)
                .font(.system(.callout, design: .monospaced))

            ControlGroup {
                Button {
                    model.zoomOut()
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .help("Уменьшить масштаб (X)")

                Button {
                    model.zoomToFit()
                } label: {
                    Text("Целиком")
                }
                .help("Показать весь файл (F)")

                Button {
                    model.zoomIn()
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .help("Увеличить масштаб (Z)")
            }
            .fixedSize()
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}
