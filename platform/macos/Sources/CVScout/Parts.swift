import CVScoutCore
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

/// Five boxes, filled up to the rating: more orange is a better chance. All empty means nobody has rated it yet.
struct FitTrack: View {
    let fit: Int
    var reason: String?

    var body: some View {
        let label = fit == 0 ? "not rated yet" : "\(fit) of 5"
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { Octagon().fill($0 <= fit ? Color.brand : .cellEmpty).frame(width: 14, height: 14) }
        }
        .fixedSize()
        .help(fit == 0 ? "0: not rated yet" : [label, reason].compactMap { $0 }.joined(separator: ": "))
        .accessibilityElement().accessibilityLabel("Fit: \(label)")
    }
}

/// How far a job is. It's orange when nothing more happens until the user does something.
struct ProgressLabel: View {
    let progress: JobProgress

    var body: some View { Text(progress.name).font(.mono(12)).foregroundStyle(RowColor(progress.isYours ? .brandInk : .muted)).lineLimit(1) }
}

/// Lists to choose from, next to each other.
struct Tabs<Choice: Hashable>: View {
    let label: String
    @Binding var choice: Choice
    let choices: [(value: Choice, name: String)]

    init(_ label: String, _ choice: Binding<Choice>, _ choices: [(value: Choice, name: String)]) {
        (self.label, _choice, self.choices) = (label, choice, choices)
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(choices, id: \.value) { item in
                let isCurrent = item.value == choice
                Button(item.name) { choice = item.value }
                    .buttonStyle(.plain).font(.mono(12)).tracking(0.6).lineLimit(1).fixedSize()
                    .foregroundStyle(isCurrent ? Color.primaryInk : .muted)
                    .padding(.horizontal, 10).frame(height: 35)
                    .background(isCurrent ? Color.primaryFill : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

/// Text of a few lines.
struct TextBox: View {
    let label: String
    @Binding var text: String
    var lines = 2...8

    var body: some View {
        TextField(label, text: $text, prompt: Text(""), axis: .vertical).lineLimit(lines).textFieldStyle(.plain).font(.mono())
            .labelsHidden().padding(10)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.mutedSoft))
    }
}

/// Text with a button to copy it.
struct Copyable: View {
    let text: String
    let label: String
    @State private var isCopied = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text).font(.mono()).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(isCopied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                isCopied = true
            }
            .buttonStyle(.small).accessibilityLabel("Copy \(label)")
        }
        .padding(10).background(Color.rowHover, in: RoundedRectangle(cornerRadius: 6))
        .task(id: isCopied) {
            guard isCopied, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            isCopied = false
        }
    }
}

/// Opens a page in the user's browser.
struct OutsideButton: View {
    let name: String
    let url: String

    init(_ name: String, _ url: String) { (self.name, self.url) = (name, url) }

    var body: some View {
        // Addresses come from job sites, so nothing but a web page may be opened.
        Button(name) { if let link = webLink(url) { NSWorkspace.shared.open(link) } }.help(url)
    }
}

func webLink(_ text: String) -> URL? { URL(string: text).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil } }

/// Opens a resume in the user's PDF app.
struct ResumeButton: View {
    let store: Store
    let name: String
    let file: String

    var body: some View {
        Button(name) { if let url = try? store.resumeFile(file) { NSWorkspace.shared.open(url) } else { NSSound.beep() } }
    }
}
