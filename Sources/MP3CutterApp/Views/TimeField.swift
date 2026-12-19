import Foundation
import SwiftUI

/// Formatting and parsing of time stamps shown in the interface.
enum TimeFormatting {
    /// "1:23.456", with hours when needed: "1:02:03.400".
    static func stamp(_ time: TimeInterval) -> String {
        let clamped = max(time, 0)
        let total = Int((clamped * 1000).rounded())
        let milliseconds = total % 1000
        let seconds = total / 1000 % 60
        let minutes = total / 60_000 % 60
        let hours = total / 3_600_000
        if hours > 0 {
            return String(format: "%d:%02d:%02d.%03d", hours, minutes, seconds, milliseconds)
        }
        return String(format: "%d:%02d.%03d", minutes, seconds, milliseconds)
    }

    /// Short form without fractions: "1:23".
    static func short(_ time: TimeInterval) -> String {
        let total = Int(max(time, 0).rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Label for a ruler tick; fractions only when the ticks are that close.
    static func tick(_ time: TimeInterval, step: TimeInterval) -> String {
        step < 1 ? stamp(time) : short(time)
    }

    /// Accepts "12", "12.5", "1:02", "1:02.5", "1:02:03.5" and "," as the decimal mark.
    static func parse(_ text: String) -> TimeInterval? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (1...3).contains(parts.count) else { return nil }
        var values: [Double] = []
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            values.append(value)
        }
        var time = 0.0
        for value in values {
            time = time * 60 + value
        }
        return time
    }
}

/// A time stamp that can be typed over or nudged with the arrow keys.
/// Up/Down step by 10 ms, with Shift 1 ms, with Option 100 ms.
struct TimeField: View {
    let title: String
    @Binding var value: TimeInterval
    var range: ClosedRange<TimeInterval> = 0...(.greatestFiniteMagnitude)
    /// Called with `true` when editing starts and `false` when it ends, so the
    /// whole edit becomes one undo step.
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.system(.callout, design: .monospaced))
            .monospacedDigit()
            .focused($isFocused)
            .frame(minWidth: 96)
            .accessibilityLabel(title)
            .onAppear { text = TimeFormatting.stamp(value) }
            .onChange(of: text) { _, newText in
                // A complete stamp is applied while it is typed, so the markers
                // follow; the text itself is normalised once editing ends.
                guard let parsed = TimeFormatting.parse(newText) else { return }
                apply(parsed)
            }
            .onChange(of: value) { _, newValue in
                if !isFocused { text = TimeFormatting.stamp(newValue) }
            }
            .onChange(of: isFocused) { _, focused in
                if focused {
                    onEditingChanged(true)
                } else {
                    commit()
                    onEditingChanged(false)
                }
            }
            .onSubmit { commit() }
            .onKeyPress(phases: .down) { press in
                if press.key == .upArrow { return nudge(+1, modifiers: press.modifiers) }
                if press.key == .downArrow { return nudge(-1, modifiers: press.modifiers) }
                return .ignored
            }
    }

    private func nudge(_ direction: Double, modifiers: EventModifiers) -> KeyPress.Result {
        let step: TimeInterval = modifiers.contains(.shift) ? 0.001 : modifiers.contains(.option) ? 0.1 : 0.01
        value = min(max(value + direction * step, range.lowerBound), range.upperBound)
        text = TimeFormatting.stamp(value)
        return .handled
    }

    private func commit() {
        guard let parsed = TimeFormatting.parse(text) else {
            text = TimeFormatting.stamp(value)
            return
        }
        apply(parsed)
        text = TimeFormatting.stamp(value)
    }

    private func apply(_ parsed: TimeInterval) {
        let clamped = min(max(parsed, range.lowerBound), range.upperBound)
        if clamped != value { value = clamped }
    }
}
