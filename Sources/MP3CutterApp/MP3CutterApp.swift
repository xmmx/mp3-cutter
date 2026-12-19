import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Started without a bundle (swift run): behave like a regular app anyway.
        if Bundle.main.bundleIdentifier == nil {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier == nil {
            NSApp.activate(ignoringOtherApps: true)
        }
        if let model {
            Snapshot.run(model: model)
        }
    }

    // One window with one file: closing it quits the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// An export still running is cancelled and cleaned up before the app goes away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isExporting else { return .terminateNow }
        model.cancelExport()
        Task { @MainActor in
            await model.waitForExportToEnd()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        NotificationCenter.default.post(name: AppCommands.openFiles, object: nil, userInfo: ["urls": urls])
    }
}

@main
struct MP3CutterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let settings: AppSettings
    private let model: AppModel
    private let shortcuts = ShortcutMonitor()

    init() {
        let settings = AppSettings()
        let model = AppModel(settings: settings)
        self.settings = settings
        self.model = model
        shortcuts.onShortcut = { model.handle($0) }
        delegate.model = model
    }

    var body: some Scene {
        Window("MP3 Cutter", id: "main") {
            ContentView(settings: settings)
                .environment(model)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            // SwiftUI does not refresh menu items once they are built, so the
            // commands carry no state of their own; the actions check it instead.
            CommandGroup(replacing: .newItem) {
                Button("Открыть…") {
                    model.showOpenPanel()
                }
                .keyboardShortcut("o")
                Divider()
                Button("Экспорт") {
                    model.export()
                }
                .keyboardShortcut("e")
                Button("Разделить по курсору") {
                    model.split()
                }
                .keyboardShortcut("d")
                Divider()
                Button("Настройки…") {
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
                .keyboardShortcut(",")
            }
            CommandMenu("Выделение") {
                // ⌘A is taken by ShortcutMonitor, as the Edit menu's item keeps it otherwise.
                Button("Выделить всё (⌘A)") {
                    model.selectAll()
                }
                Button("Начало выделения — в позиции курсора") {
                    model.markStartAtPlayhead()
                }
                .keyboardShortcut("i", modifiers: [])
                Button("Конец выделения — в позиции курсора") {
                    model.markEndAtPlayhead()
                }
                .keyboardShortcut("o", modifiers: [])
                Divider()
                Button("Оставить выделение") {
                    model.setMode(.keepSelection)
                }
                Button("Удалить выделение") {
                    model.setMode(.removeSelection)
                }
            }
            CommandMenu("Воспроизведение") {
                Button("Воспроизвести / пауза") {
                    model.togglePlay()
                }
                .keyboardShortcut(.space, modifiers: [])
                Button("Повторять") {
                    model.isLooping.toggle()
                }
                .keyboardShortcut("l", modifiers: [])
                Divider()
                // ⌘← and ⌘→ are taken by ShortcutMonitor rather than the menu,
                // so that they keep moving the caret while a time is being typed.
                Button("К началу (⌘←)") {
                    model.handle(.jumpToStart)
                }
                Button("К концу (⌘→)") {
                    model.handle(.jumpToEnd)
                }
                Button("Курсор назад на 100 мс") {
                    model.handle(.nudgePlayhead(-0.1))
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                Button("Курсор вперёд на 100 мс") {
                    model.handle(.nudgePlayhead(0.1))
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
            }
            CommandMenu("Масштаб") {
                Button("Увеличить") {
                    model.zoomIn()
                }
                .keyboardShortcut("=", modifiers: .command)
                Button("Уменьшить") {
                    model.zoomOut()
                }
                .keyboardShortcut("-", modifiers: .command)
                Button("Показать целиком") {
                    model.zoomToFit()
                }
                .keyboardShortcut("f", modifiers: .command)
            }
        }
        Settings {
            SettingsSheet(settings: settings)
        }
    }
}
