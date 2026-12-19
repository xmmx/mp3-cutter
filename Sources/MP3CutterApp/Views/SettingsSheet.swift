import MP3CutterCore
import SwiftUI

struct SettingsSheet: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Новый файл") {
                Toggle("Fade In включён", isOn: $settings.fadeInEnabled)
                Toggle("Fade Out включён", isOn: $settings.fadeOutEnabled)
                LabeledContent("Длительность Fade In") {
                    TextField("с", value: $settings.defaultFadeIn, format: .number.precision(.fractionLength(2)).grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                    Text("с").foregroundStyle(.secondary)
                }
                LabeledContent("Длительность Fade Out") {
                    TextField("с", value: $settings.defaultFadeOut, format: .number.precision(.fractionLength(2)).grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                    Text("с").foregroundStyle(.secondary)
                }
                Toggle("Кроссфейд при удалении из середины", isOn: $settings.crossfadeEnabled)
                LabeledContent("Кроссфейд") {
                    TextField("мс", value: $settings.crossfadeMilliseconds, format: .number.precision(.fractionLength(0)).grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                    Text("мс").foregroundStyle(.secondary)
                }
            }

            Section("Экспорт") {
                Picker("Качество при перекодировании", selection: $settings.quality) {
                    ForEach(MP3Quality.presets, id: \.rawValue) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
                Toggle("По умолчанию брать параметры исходного файла", isOn: $settings.matchSourceQuality)
                TextField("Суффикс имени файла", text: $settings.cutSuffix)
                    .frame(width: 160)
                Toggle("Показывать результат в Finder", isOn: $settings.revealAfterExport)
            }

            Section("Горячие клавиши") {
                LabeledContent("Воспроизвести / пауза", value: "Пробел")
                LabeledContent("Начало / конец выделения в позиции курсора", value: "I / O")
                LabeledContent("Начало / конец при перетаскивании на волне", value: "⌘ / ⇧")
                LabeledContent("Курсор на 10 мс / 100 мс", value: "← → с Shift / без")
                LabeledContent("К началу / к концу", value: "⌘← / ⌘→")
                LabeledContent("Выделить весь файл", value: "⌘A, Esc или двойной щелчок по волне")
                LabeledContent("Увеличить / уменьшить масштаб", value: "Z / X, ⌘+ / ⌘−, ⌘ колесо, щипок")
                LabeledContent("Показать целиком", value: "F / ⌘F")
                LabeledContent("Повтор воспроизведения", value: "L")
                LabeledContent("Экспорт / разделить по курсору", value: "⌘E / ⌘D")
            }

            Section("О программе") {
                LabeledContent("Версия", value: "1.0")
                LabeledContent("Кодирование MP3", value: "LAME 4.0, LGPL")
                Text("Обрезка без потерь копирует кадры MP3 как есть, а начало и конец получаются сэмпло-точными за счёт encoder delay и padding в LAME-теге. Проигрыватели с поддержкой gapless (Apple Music, QuickTime, VLC, ffmpeg) воспроизводят результат точно по границам; остальные могут добавить до 50 мс звука перед началом.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(height: 620)
    }
}
