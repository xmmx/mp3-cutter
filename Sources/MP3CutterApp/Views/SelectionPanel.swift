import MP3CutterCore
import SwiftUI

/// Start and end markers, the edit mode and the crossfade.
struct SelectionPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        GroupBox("Выделение") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Режим", selection: Binding(get: { model.state.mode }, set: { model.setMode($0) })) {
                    Text("Оставить выделение").tag(EditState.Mode.keepSelection)
                    Text("Удалить выделение").tag(EditState.Mode.removeSelection)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack(spacing: 8) {
                    TimeField(title: "Начало", value: startBinding, range: 0...max(model.duration, 0), onEditingChanged: editingChanged("Начало"))
                    TimeField(title: "Конец", value: endBinding, range: 0...max(model.duration, 0), onEditingChanged: editingChanged("Конец"))
                }
                HStack(spacing: 8) {
                    Text("Длительность")
                        .foregroundStyle(.secondary)
                    Text(TimeFormatting.stamp(model.state.selection.duration))
                        .font(.system(.callout, design: .monospaced))
                    Spacer()
                    Button("Выделить всё") {
                        model.selectAll()
                    }
                }

                if model.state.mode == .removeSelection {
                    Divider()
                    Toggle(isOn: Binding(get: { model.state.fades.crossfadeEnabled }, set: { model.setCrossfadeEnabled($0) })) {
                        Text("Склеивать с кроссфейдом")
                    }
                    HStack {
                        TextField("мс", value: Binding(
                            get: { model.state.fades.crossfadeDuration * 1000 },
                            set: { model.setCrossfadeDuration(min(max($0, 0), 100) / 1000) }
                        ), format: .number.precision(.fractionLength(0)).grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 60)
                            .accessibilityLabel("Длительность кроссфейда в миллисекундах")
                        Text("мс")
                            .foregroundStyle(.secondary)
                    }
                    .disabled(!model.state.fades.crossfadeEnabled)
                    Text(model.state.fades.crossfadeEnabled
                         ? "Стык получится чистым, но звук будет перекодирован."
                         : "Файл режется без потерь, но на стыке будет короткая пауза — около 35 мс.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var startBinding: Binding<TimeInterval> {
        Binding(get: { model.state.selection.start }, set: { model.setSelectionStart($0) })
    }

    private var endBinding: Binding<TimeInterval> {
        Binding(get: { model.state.selection.end }, set: { model.setSelectionEnd($0) })
    }

    private func editingChanged(_ name: String) -> (Bool) -> Void {
        { editing in
            if editing {
                model.beginContinuousEdit()
            } else {
                model.endContinuousEdit(named: name)
            }
        }
    }
}
