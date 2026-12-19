import AppKit
import MP3CutterCore
import SwiftUI

/// How the result is written, where, and the buttons that do it.
struct ExportPanel: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var settings: AppSettings
    @State private var isChoosingFolder = false

    var body: some View {
        GroupBox("Экспорт") {
            VStack(alignment: .leading, spacing: 10) {
                methodRow

                if model.exportMethod == .reencoded {
                    Picker("Качество", selection: Binding(
                        get: { settings.matchSourceQuality ? .abr(0) : settings.quality },
                        set: { value in
                            if value == .abr(0) {
                                settings.matchSourceQuality = true
                            } else {
                                settings.matchSourceQuality = false
                                settings.quality = value
                            }
                        }
                    )) {
                        ForEach(MP3Quality.presets, id: \.rawValue) { quality in
                            Text(quality == .recommended ? "\(quality.label), рекомендуется" : quality.label).tag(quality)
                        }
                        Text("Как в исходном файле").tag(MP3Quality.abr(0))
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("Качество перекодирования")
                }

                HStack(spacing: 8) {
                    TextField("Имя файла", text: Binding(get: { model.outputFileName }, set: { model.outputFileName = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Имя файла")
                    folderMenu
                }

                notes

                HStack {
                    Button("Экспорт") {
                        model.export()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!model.canExport || model.exportPhase != .idle)
                    .help(model.canExport ? "Записать результат (⌘E)" : "В результате не остаётся звука")

                    Button("Разделить по курсору") {
                        model.split()
                    }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(!model.canSplit || model.exportPhase != .idle)
                    .help("Разрезать файл в позиции курсора на две части без потерь (⌘D)")

                    Spacer()

                    if case .running(let progress) = model.exportPhase {
                        ProgressView(value: progress)
                            .frame(width: 110)
                        Button("Отмена") {
                            model.cancelExport()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var methodRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: model.exportMethod == .lossless ? "checkmark.seal.fill" : "waveform")
                .foregroundStyle(model.exportMethod == .lossless ? Color.green : Color.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.exportMethod == .lossless ? "Без потерь" : "Перекодирование MP3")
                    .font(.headline)
                Text(model.exportMethodExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var folderMenu: some View {
        Menu {
            Button("Рядом с исходным файлом") {
                settings.outputFolder = nil
            }
            Button("Выбрать папку…") {
                chooseFolder()
            }
            if settings.outputFolder != nil {
                Divider()
                Button("Вернуть папку исходного файла") {
                    settings.outputFolder = nil
                }
            }
        } label: {
            Image(systemName: "folder")
        }
        .menuStyle(.borderedButton)
        .fixedSize()
        .accessibilityLabel("Папка для результатов")
        .help("Куда сохранять: \(OutputNaming.directory(for: model.document?.url ?? URL(fileURLWithPath: "/"), settings: settings).path)")
    }

    @ViewBuilder
    private var notes: some View {
        if let result = model.exportResult {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Папка для результатов"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Выбрать"
        panel.directoryURL = model.document?.url.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputFolder = url
        }
    }
}
