import SwiftUI

extension View {
    /// The frame of a text field or a menu, as tall as a button.
    func fieldFrame() -> some View {
        padding(.horizontal, 10).frame(height: 35).background(Color.page, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.mutedSoft))
    }
}

struct ScoutField: View {
    let label: String
    @Binding var text: String

    init(_ label: String, text: Binding<String>) { (self.label, _text) = (label, text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).microLabel()
            TextField(label, text: $text, prompt: Text("")).textFieldStyle(.plain).font(.mono()).labelsHidden().fieldFrame()
        }
    }
}

struct SearchField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.mutedSoft).accessibilityHidden(true)
            TextField("Search", text: $text).textFieldStyle(.plain).font(.mono()).focused($isFocused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.mutedSoft) }
                    .buttonStyle(.plain).accessibilityLabel("Clear the search")
            }
        }
        .fieldFrame()
        // Command-F goes to the search, as in other apps.
        .background { Button("Search") { isFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
    }
}

/// A menu to choose one of a few things from.
struct ScoutPicker<Choice: Hashable>: View {
    let label: String
    @Binding var choice: Choice
    let choices: [(value: Choice, name: String)]

    init(_ label: String, _ choice: Binding<Choice>, _ choices: [(value: Choice, name: String)]) {
        (self.label, _choice, self.choices) = (label, choice, choices)
    }

    var body: some View {
        Menu {
            Picker(label, selection: $choice) { ForEach(choices, id: \.value) { Text($0.name).tag($0.value) } }
                .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(choices.first { $0.value == choice }?.name ?? "").font(.mono(12)).foregroundStyle(Color.ink).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.mutedSoft)
            }
            .fieldFrame().contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(label).accessibilityValue(choices.first { $0.value == choice }?.name ?? "")
    }
}

/// A choice in a form, under its label.
struct LabeledPicker<Choice: Hashable>: View {
    let label: String
    @Binding var choice: Choice
    let choices: [(value: Choice, name: String)]

    init(_ label: String, _ choice: Binding<Choice>, _ choices: [(value: Choice, name: String)]) {
        (self.label, _choice, self.choices) = (label, choice, choices)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).microLabel()
            ScoutPicker(label, $choice, choices)
        }
    }
}

struct SmallButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 5)
            configuration.label.font(.mono(11)).foregroundStyle(Color.ink).lineLimit(1)
                .padding(.horizontal, 8).frame(height: 25).background(Color.page, in: shape)
                .overlay(shape.strokeBorder(isHovered && isEnabled ? Color.borderStrong : .borderSoft)).contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == SmallButtonStyle {
    static var small: SmallButtonStyle { .init() }
}

/// Such as "3 hours ago".
func ago(_ date: Date) -> String {
    abs(date.timeIntervalSinceNow) < 60 ? "just now" : date.formatted(.relative(presentation: .numeric))
}
