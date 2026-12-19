import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var settings: AppSettings
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @State private var isTargeted = false

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottom) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted, perform: handleDrop)
        .onAppear {
            model.undoManager = undoManager
            model.showMainWindow = { openWindow(id: "main") }
        }
        .onChange(of: undoManager) { _, manager in model.undoManager = manager }
        // The file name goes into the title bar; the summary sits under it.
        .navigationTitle(model.document?.fileName ?? "MP3 Cutter")
        .navigationSubtitle(model.document?.summary ?? "")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.showOpenPanel()
                } label: {
                    Label("Открыть", systemImage: "square.and.arrow.down")
                }
                .help("Открыть MP3 (⌘O)")

                Button {
                    model.zoomToFit()
                } label: {
                    Label("Целиком", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .help("Показать весь файл (F)")
                .disabled(!model.hasDocument)
            }
        }
        .alert(
            "Не получилось",
            isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert(
            "Файл уже существует",
            isPresented: Binding(get: { model.overwritePrompt != nil }, set: { if !$0 { model.overwritePrompt = nil } })
        ) {
            Button("Заменить") { model.confirmOverwrite() }
            Button("Отмена", role: .cancel) { model.cancelOverwrite() }
        } message: {
            Text("«\(model.overwritePrompt?.url.lastPathComponent ?? "")» уже есть в этой папке. Заменить его новым файлом?")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let toast = model.toast {
            editor
                .overlay(alignment: .bottom) {
                    ToastView(
                        toast: toast,
                        onDismiss: { model.dismissToast() },
                        onReveal: { model.revealInFinder($0) },
                        onOpen: { NSWorkspace.shared.open($0) }
                    )
                    .padding(.bottom, 12)
                }
        } else {
            switch model.loadState {
            case .ready:
                editor
            case .loading:
                ProgressView(value: model.loadProgress) {
                    Text("Открываю файл…")
                }
                .controlSize(.large)
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .idle, .failed:
                DropZone(isOpening: { model.showOpenPanel() }, isTargeted: isTargeted)
            }
        }
    }

    private var editor: some View {
        VStack(spacing: 0) {
            WaveformEditor()
            VStack(spacing: 12) {
                TransportBar()
                HStack(alignment: .top, spacing: 12) {
                    SelectionPanel()
                        .frame(maxHeight: .infinity)
                    FadesPanel()
                        .frame(maxHeight: .infinity)
                    ExportPanel(settings: settings)
                        .frame(maxHeight: .infinity)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        let type = UTType.fileURL.identifier
        provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
            guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            Task { @MainActor in
                model.open(url: url)
            }
        }
        return true
    }
}
