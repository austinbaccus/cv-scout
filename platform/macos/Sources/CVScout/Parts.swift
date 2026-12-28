import CVScoutCore
import SwiftUI

extension View {
    /// A search field in the toolbar. Command-F goes to it, and Return goes back to the page.
    func search(_ text: Binding<String>) -> some View { modifier(PageSearch(text: text)) }
}

private struct PageSearch: ViewModifier {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .searchable(text: $text, placement: .toolbar)
            .searchFocused($isFocused)
            .onSubmit(of: .search) { stopTyping() }
            .background { Button("Find") { isFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
    }
}

/// A menu to choose one of a few things from.
struct Choices<Choice: Hashable>: View {
    let label: String
    @Binding var choice: Choice
    let choices: [(value: Choice, name: String)]

    init(_ label: String, _ choice: Binding<Choice>, _ choices: [(value: Choice, name: String)]) {
        (self.label, _choice, self.choices) = (label, choice, choices)
    }

    var body: some View {
        Picker(label, selection: $choice) { ForEach(choices, id: \.value) { Text($0.name).tag($0.value) } }
    }
}

/// The Mac's own pop-up button, for a table row. SwiftUI's picker makes all choices of all rows before anyone looks at them.
struct RowChoices<Choice: Hashable>: NSViewRepresentable {
    let label: String
    @Binding var choice: Choice
    let choices: [Choice]
    let name: (Choice) -> String

    init(_ label: String, _ choice: Binding<Choice>, _ choices: [Choice], name: @escaping (Choice) -> String) {
        (self.label, _choice, self.choices, self.name) = (label, choice, choices, name)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        (button.target, button.action) = (context.coordinator, #selector(Coordinator.pick))
        button.menu?.delegate = context.coordinator
        context.coordinator.button = button
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.row = self
        context.coordinator.show(in: button)
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        CGSize(width: proposal.replacingUnspecifiedDimensions(by: CGSize(width: 130, height: 0)).width, height: nsView.intrinsicContentSize.height)
    }

    @MainActor final class Coordinator: NSObject, NSMenuDelegate {
        var row: RowChoices
        weak var button: NSPopUpButton?

        init(_ row: RowChoices) { self.row = row }

        /// Until the menu opens, only the current choice is in it.
        func show(in button: NSPopUpButton) {
            let current = row.name(row.choice)
            guard button.titleOfSelectedItem != current else { return }
            button.removeAllItems()
            button.addItem(withTitle: current)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            for choice in row.choices { menu.addItem(withTitle: row.name(choice), action: nil, keyEquivalent: "") }
            button?.selectItem(at: row.choices.firstIndex(of: row.choice) ?? -1)
        }

        @objc func pick(_ button: NSPopUpButton) {
            let picked = button.titleOfSelectedItem
            if let choice = row.choices.first(where: { row.name($0) == picked }), choice != row.choice { row.choice = choice }
        }
    }
}

/// The Mac's own level indicator, which SwiftUI has no view for.
struct LevelIndicator: NSViewRepresentable {
    let style: NSLevelIndicator.Style
    let value: Int
    let most: Int
    var color = NSColor.controlAccentColor

    func makeNSView(context: Context) -> NSLevelIndicator {
        let view = NSLevelIndicator()
        view.isEditable = false
        view.placeholderVisibility = .always
        return view
    }

    func updateNSView(_ view: NSLevelIndicator, context: Context) {
        (view.levelIndicatorStyle, view.minValue, view.maxValue) = (style, 0, Double(most))
        view.doubleValue = Double(value)
        // A selected row has the accent color behind it.
        let fill = context.environment.backgroundProminence == .increased ? NSColor.alternateSelectedControlTextColor : color
        (view.fillColor, view.warningFillColor, view.criticalFillColor) = (fill, fill, fill)
    }
}

/// Stars for the rating: more is a better chance. Without any, nobody has rated it yet.
struct FitTrack: View {
    let fit: Int
    var reason: String?

    var body: some View {
        let label = fit == 0 ? "not rated yet" : "\(fit) of 5"
        LevelIndicator(style: .rating, value: fit, most: 5).frame(width: 68, height: 14)
            .help(fit == 0 ? "Not rated yet" : [label, reason].compactMap { $0 }.joined(separator: ": "))
            .accessibilityElement().accessibilityLabel("Fit: \(label)")
    }
}

/// How far a job is. It's orange when nothing more happens until the user does something.
struct ProgressLabel: View {
    let progress: JobProgress

    var body: some View {
        HStack(spacing: 6) {
            if progress.isYours { Circle().fill(RowColor(.orange)).frame(width: 7, height: 7).accessibilityHidden(true) }
            Text(progress.name).foregroundStyle(progress.isYours ? .primary : .secondary).lineLimit(1)
        }
    }
}

/// Text of a few lines.
struct TextBox: View {
    let label: String
    @Binding var text: String
    var lines = 2...8

    var body: some View {
        TextField(label, text: $text, prompt: Text(""), axis: .vertical).lineLimit(lines).textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.leading).labelsHidden()
    }
}

/// Text with a button to copy it.
struct Copyable: View {
    let text: String
    let label: String
    var isCode = true
    @State private var isCopied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).font(isCode ? .callout.monospaced() : .body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                isCopied = true
            } label: {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc").frame(width: 16)
            }
            .buttonStyle(.borderless).help("Copy").accessibilityLabel(isCopied ? "Copied" : "Copy \(label)")
        }
        .padding(.horizontal, 10).padding(.vertical, 8).inset()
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

/// Something the user should know before going on.
struct Banner: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle").foregroundStyle(.secondary) }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).inset()
    }
}

struct ProblemText: View {
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}

/// What a page shows while it has nothing to list.
struct Nothing: View {
    let title: String
    let icon: String
    let text: String

    init(_ title: String, _ icon: String, _ text: String) { (self.title, self.icon, self.text) = (title, icon, text) }

    var body: some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(text)).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What a dialog looks like: a title, a form, and the buttons at the bottom right.
struct Dialog<Content: View, Buttons: View>: View {
    let title: String
    var problem: String?
    let content: Content
    let buttons: Buttons

    init(_ title: String, problem: String?, @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons) {
        (self.title, self.problem, self.content, self.buttons) = (title, problem, content(), buttons())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content.fixedSize(horizontal: false, vertical: true)
            if let problem { ProblemText(text: problem) }
            HStack { buttons }.padding(.top, 4)
        }
        .padding(20).frame(width: 500, alignment: .leading)
    }
}

/// Something the open page can do that is also in the File menu.
struct PageCommand: Identifiable, Equatable {
    let name: String
    var key: KeyEquivalent?
    var isEnabled = true
    let run: @MainActor () -> Void

    var id: String { name }

    static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.isEnabled == b.isEnabled }
}

extension FocusedValues {
    @Entry var pageCommands: [PageCommand]?
}
