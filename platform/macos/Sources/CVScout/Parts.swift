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

extension View {
    /// Says what a size means once, and again when it's done changing. During a resize it would be for each step, and making a table
    /// again takes long.
    func onSettledChange<Value: Equatable & Sendable>(
        of value: @escaping @Sendable (GeometryProxy) -> Value, action: @escaping @MainActor (Value) -> Void
    ) -> some View { modifier(Settled(value: value, action: action)) }

    /// For a table that shows more columns from each of these widths. It's made anew when they change, because the app crashes now and
    /// then when a table that is being laid out gets another column: AppKit then says "Invalid view geometry: width is NaN".
    func anewForColumns(from widths: [CGFloat], at width: CGFloat) -> some View { id(widths.count { width > $0 }) }

    /// While the user drags the window's edge, its width changes in steps of a few points, and it's exact again after that. For what
    /// takes long to lay out, such as long text: most sizes that the window gets then need no new layout. speed_test.sh measures it.
    func steppedWhileResizing() -> some View { modifier(Stepped()) }
}

private struct Settled<Value: Equatable & Sendable>: ViewModifier {
    let value: @Sendable (GeometryProxy) -> Value
    let action: @MainActor (Value) -> Void
    /// The last change, which waits for another one. nil before the first, which doesn't wait.
    @State private var waiting: Task<Void, Never>?

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Value.self, of: value) { new in
            let isFirst = waiting == nil
            waiting?.cancel()
            if isFirst { action(new) }
            waiting = Task {
                guard !isFirst, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                action(new)
            }
        }
    }
}

private struct Stepped: ViewModifier {
    @State private var isResizing = false

    func body(content: Content) -> some View {
        SteppedWidth(step: isResizing ? 32 : 1) { content }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willStartLiveResizeNotification)) { _ in isResizing = true }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { _ in isResizing = false }
    }
}

private struct SteppedWidth: Layout {
    let step: CGFloat

    private func stepped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let width = proposal.width, width.isFinite, width > step else { return proposal }
        return ProposedViewSize(width: (width / step).rounded(.down) * step, height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(stepped(proposal)) else { return .zero }
        return CGSize(width: max(size.width, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: stepped(ProposedViewSize(width: bounds.width, height: proposal.height)))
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

/// A menu to choose from in a table row. A bordered picker is an AppKit view, and those are what makes a table slow: each one that
/// scrolls into view lays out the window again. This menu is drawn by SwiftUI, and has no choices until it opens.
/// speed_test.sh measures it.
struct RowChoices<Choice: Hashable>: View {
    let label: String
    @Binding var choice: Choice
    let choices: [Choice]
    let name: (Choice) -> String

    init(_ label: String, _ choice: Binding<Choice>, _ choices: [Choice], name: @escaping (Choice) -> String) {
        (self.label, _choice, self.choices, self.name) = (label, choice, choices, name)
    }

    var body: some View {
        Menu {
            Picker(label, selection: $choice) { ForEach(choices, id: \.self) { Text(name($0)).tag($0) } }
                .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(name(choice)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 22).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel(label).accessibilityValue(name(choice))
    }
}

/// Stars for the rating: more is a better chance. Without any, nobody has rated it yet.
struct FitTrack: View {
    let fit: Int
    var reason: String?

    var body: some View {
        let label = fit == 0 ? "not rated yet" : "\(fit) of 5"
        // Not NSLevelIndicator, because tables have one in each row. See RowChoices.
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: n <= fit ? "star.fill" : "star").foregroundStyle(n <= fit ? AnyShapeStyle(RowColor(.accentColor)) : AnyShapeStyle(.tertiary))
            }
        }
        .font(.system(size: 11))
            .help(fit == 0 ? "Not rated yet" : [label, reason].compactMap { $0 }.joined(separator: ": "))
            .accessibilityElement().accessibilityLabel("Fit: \(label)")
    }
}

/// How far a job is. It's orange when nothing more happens until the user does something.
struct ProgressLabel: View {
    let progress: JobProgress
    /// Says what the user has to do, when it's known.
    var attention: Attention?

    var body: some View {
        let name = attention?.name ?? progress.name
        HStack(spacing: 6) {
            if progress.isYours { Circle().fill(RowColor(.orange)).frame(width: 7, height: 7).accessibilityHidden(true) }
            Text(name).foregroundStyle(progress.isYours ? .primary : .secondary).lineLimit(1).help(name)
        }
    }
}

/// Which of the applications that wait for the user to show, by what they need.
struct AttentionFilter: View {
    @Binding var shown: Attention?

    var body: some View { Choices("What It Needs", $shown, [(nil, "All")] + Attention.allCases.map { ($0, $0.name) }) }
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

extension View {
    /// Buttons in a table row, drawn by SwiftUI for the same reason as RowChoices.
    func inRow() -> some View { buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary) }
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
        Button(name) { openResume(file, in: store) }
    }
}

@MainActor func openResume(_ file: String, in store: Store) {
    if let url = try? store.resumeFile(file) { NSWorkspace.shared.open(url) } else { NSSound.beep() }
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
