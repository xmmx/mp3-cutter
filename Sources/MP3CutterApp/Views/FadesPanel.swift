import MP3CutterCore
import SwiftUI

/// Fade in, fade out and the shape of their ramps.
struct FadesPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GroupBox("Фейды") {
            VStack(alignment: .leading, spacing: 10) {
                fadeRow(
                    title: "Fade In",
                    enabled: Binding(get: { model.state.fades.fadeIn.isEnabled }, set: { model.setFadeInEnabled($0) }),
                    duration: Binding(get: { model.state.fades.fadeIn.duration }, set: { model.setFadeInDuration($0) }),
                    name: "Фейд в начале"
                )
                fadeRow(
                    title: "Fade Out",
                    enabled: Binding(get: { model.state.fades.fadeOut.isEnabled }, set: { model.setFadeOutEnabled($0) }),
                    duration: Binding(get: { model.state.fades.fadeOut.duration }, set: { model.setFadeOutDuration($0) }),
                    name: "Фейд в конце"
                )

                Picker("Кривая", selection: Binding(get: { model.state.fades.curve }, set: { model.setCurve($0) })) {
                    ForEach(FadeCurve.allCases) { curve in
                        Text(curve.label).tag(curve)
                    }
                }
                .accessibilityLabel("Кривая фейда")
                .disabled(!model.state.fades.hasFades)

                Text("Длительность фейда можно тянуть за круглый маркер прямо на волне.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fadeRow(title: String, enabled: Binding<Bool>, duration: Binding<TimeInterval>, name: String) -> some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: enabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .frame(width: 108, alignment: .leading)
                .accessibilityLabel(title)
            Slider(value: duration, in: 0...Fade.maximumDuration) { editing in
                // The whole drag is one undo step.
                if editing {
                    model.beginContinuousEdit()
                } else {
                    model.endContinuousEdit(named: name)
                }
            }
            .accessibilityLabel("Длительность \(title)")
            .disabled(!enabled.wrappedValue)
            TextField("с", value: duration, format: .number.precision(.fractionLength(2)).grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 60)
                .accessibilityLabel("Длительность \(title) в секундах")
                .disabled(!enabled.wrappedValue)
            Text("с")
                .foregroundStyle(.secondary)
        }
    }
}
