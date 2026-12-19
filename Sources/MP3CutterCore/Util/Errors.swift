import Foundation

/// Errors surfaced to the user. `errorDescription` is shown as-is, so the
/// strings are written in the language of the UI.
public enum CutterError: LocalizedError {
    case cannotOpen(String)
    case unsupportedFormat(String)
    case encoderFailure(code: Int)
    case fileExists(URL)
    case writeFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let reason):
            "Не удалось открыть файл: \(reason)"
        case .unsupportedFormat(let reason):
            "Неподдерживаемый формат: \(reason)"
        case .encoderFailure(let code):
            "Ошибка кодирования MP3 (код \(code))"
        case .fileExists(let url):
            "Файл уже существует: \(url.lastPathComponent)"
        case .writeFailed(let reason):
            "Не удалось сохранить файл: \(reason)"
        case .cancelled:
            "Экспорт отменён"
        }
    }
}
