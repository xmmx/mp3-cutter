import Foundation
import MP3CutterCore

/// Persistent user preferences.
@MainActor
final class AppSettings: ObservableObject {
    private let defaults: UserDefaults

    @Published var quality: MP3Quality { didSet { defaults.set(quality.rawValue, forKey: "quality") } }
    @Published var matchSourceQuality: Bool { didSet { defaults.set(matchSourceQuality, forKey: "matchSourceQuality") } }
    @Published var outputFolder: URL? { didSet { defaults.set(outputFolder?.path, forKey: "outputFolder") } }
    @Published var cutSuffix: String { didSet { defaults.set(cutSuffix, forKey: "cutSuffix") } }
    @Published var defaultFadeIn: Double { didSet { defaults.set(defaultFadeIn, forKey: "defaultFadeIn") } }
    @Published var defaultFadeOut: Double { didSet { defaults.set(defaultFadeOut, forKey: "defaultFadeOut") } }
    @Published var crossfadeEnabled: Bool { didSet { defaults.set(crossfadeEnabled, forKey: "crossfadeEnabled") } }
    @Published var crossfadeMilliseconds: Double { didSet { defaults.set(crossfadeMilliseconds, forKey: "crossfadeMilliseconds") } }
    @Published var revealAfterExport: Bool { didSet { defaults.set(revealAfterExport, forKey: "revealAfterExport") } }
    @Published var fadeInEnabled: Bool { didSet { defaults.set(fadeInEnabled, forKey: "fadeInEnabled") } }
    @Published var fadeOutEnabled: Bool { didSet { defaults.set(fadeOutEnabled, forKey: "fadeOutEnabled") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        quality = MP3Quality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .recommended
        matchSourceQuality = defaults.bool(forKey: "matchSourceQuality")
        outputFolder = defaults.string(forKey: "outputFolder").map(URL.init(fileURLWithPath:))
        cutSuffix = defaults.string(forKey: "cutSuffix") ?? "_cut"
        defaultFadeIn = defaults.object(forKey: "defaultFadeIn") as? Double ?? 1.0
        defaultFadeOut = defaults.object(forKey: "defaultFadeOut") as? Double ?? 1.5
        crossfadeEnabled = defaults.object(forKey: "crossfadeEnabled") as? Bool ?? true
        crossfadeMilliseconds = defaults.object(forKey: "crossfadeMilliseconds") as? Double ?? 10
        revealAfterExport = defaults.object(forKey: "revealAfterExport") as? Bool ?? true
        fadeInEnabled = defaults.bool(forKey: "fadeInEnabled")
        fadeOutEnabled = defaults.bool(forKey: "fadeOutEnabled")
    }
}

/// Where new files are written and what they are called.
@MainActor
enum OutputNaming {
    /// Suggested file for the edit, e.g. "Song_cut.mp3".
    static func editedFile(for source: URL, settings: AppSettings) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let suffix = settings.cutSuffix.isEmpty ? "_cut" : settings.cutSuffix
        return directory(for: source, settings: settings).appendingPathComponent("\(base)\(suffix).mp3")
    }

    /// Suggested files for a split, e.g. "Song_part1.mp3" and "Song_part2.mp3".
    static func splitFiles(for source: URL, settings: AppSettings) -> [URL] {
        let base = source.deletingPathExtension().lastPathComponent
        let folder = directory(for: source, settings: settings)
        return [folder.appendingPathComponent("\(base)_part1.mp3"), folder.appendingPathComponent("\(base)_part2.mp3")]
    }

    /// Files live next to the source unless the user chose another folder.
    static func directory(for source: URL, settings: AppSettings) -> URL {
        settings.outputFolder ?? source.deletingLastPathComponent()
    }
}
