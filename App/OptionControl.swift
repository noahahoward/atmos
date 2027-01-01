import AtmosCore
import SwiftUI

/// The right control for any scene option, so new scenes need no new interface code.
struct OptionControl: View {
    let option: SceneOption
    @Binding var values: [String: OptionValue]
    var isMediaUsed: (MediaReference) -> Bool = { _ in false }

    var body: some View {
        let current = option.resolve(values[option.id])
        switch (option.kind, current) {
        case (.toggle, .bool(let isOn)):
            Toggle(option.label, isOn: binding(isOn) { .bool($0) })
        case (.range(let range), .number(let number)):
            LabeledContent(option.label) {
                Slider(value: binding(number) { .number($0) }, in: range) { Text(option.label) }.labelsHidden().frame(width: 130)
            }
        case (.choice(let choices), .text(let id)):
            Picker(option.label, selection: binding(id) { .text($0) }) { ForEach(choices) { Text($0.label).tag($0.id) } }
        case (.color(let swatches), .text(let hex)):
            LabeledContent(option.label) {
                HStack(spacing: 6) {
                    ForEach(swatches, id: \.self) { swatch in
                        Button { values[option.id] = .text(swatch) } label: {
                            Circle().fill(color(swatch)).frame(width: 16, height: 16)
                                .overlay(Circle().strokeBorder(.primary.opacity(swatch == hex ? 0.9 : 0.2), lineWidth: swatch == hex ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Color \(swatch)")
                        .accessibilityAddTraits(swatch == hex ? .isSelected : [])
                    }
                    ColorPicker("Custom color", selection: customColor(hex), supportsOpacity: false).labelsHidden()
                }
            }
        case (.date, .text(let text)):
            DatePicker(option.label, selection: Binding(
                get: { SceneOption.date(from: text) ?? Calendar.current.startOfDay(for: Date()) },
                set: { values[option.id] = .text(SceneOption.text(from: $0)) }))
        case (.text, .text(let text)):
            TextField(option.label, text: binding(text) { .text($0) }, prompt: Text("Optional"))
        case (.media, .text(let text)):
            MediaControl(text: Binding(get: { text }, set: { new in
                // Times chosen for one video mean nothing in another.
                if new != text { values["start"] = nil; values["end"] = nil }
                values[option.id] = .text(new)
            }), isUsed: isMediaUsed)
        case (.time, .text(let text)):
            TimeField(label: option.label, text: binding(text) { .text($0) })
        default: EmptyView()
        }
    }

    private func binding<Value>(_ value: Value, _ wrap: @escaping (Value) -> OptionValue) -> Binding<Value> {
        Binding(get: { value }, set: { values[option.id] = wrap($0) })
    }

    private func color(_ hex: String) -> Color {
        let rgb = RGB(hex: hex) ?? RGB(1, 1, 1)
        return Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private func customColor(_ hex: String) -> Binding<Color> {
        Binding(get: { color(hex) }, set: { picked in
            guard let srgb = NSColor(picked).usingColorSpace(.sRGB) else { return }
            values[option.id] = .text(RGB(srgb.redComponent, srgb.greenComponent, srgb.blueComponent).hex)
        })
    }
}

/// A moment in a video, such as 1:30. Applied with Return or on leaving the field, since each change starts the video again.
private struct TimeField: View {
    let label: String
    @Binding var text: String
    @State private var typed = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(label, text: $typed, prompt: Text("0:00"))
            .focused($isFocused)
            .onAppear { typed = text }
            .onChange(of: text) { typed = text }
            .onSubmit(apply)
            .onChange(of: isFocused) { if !isFocused { apply() } }
    }

    private func apply() {
        if let seconds = ClipTime.seconds(typed) { typed = ClipTime.text(seconds) } else if !typed.trimmingCharacters(in: .whitespaces).isEmpty { typed = text } else { typed = "" }
        if typed != text { text = typed }
    }
}
