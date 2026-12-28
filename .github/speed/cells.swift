// Temporary: how long a table takes to show other rows, for each kind of control in them.
import AppKit
import SwiftUI

struct Row: Identifiable { let id: Int; var name: String { "Company \(id)" } }
@MainActor @Observable final class Model { var rows: [Row] = (0..<150).map { Row(id: $0) }; var kind = "text"; var pick = 2; var on = true }
let kinds = [
    "text", "picker", "picker small", "lazy popup", "menu plain", "menu borderless", "menu borderlessButton", "level", "stars", "track", "button", "button borderless", "button plain",
    "button link", "button accessoryBar", "button bordered small", "toggle", "help", "link",
]
let choices = ["Applied", "Phone screen", "Round 1", "Round 2", "Round 3", "Round 4", "Round 5", "Final round"]

struct Level: NSViewRepresentable {
    func makeNSView(context: Context) -> NSLevelIndicator { let v = NSLevelIndicator(); v.levelIndicatorStyle = .rating; v.maxValue = 5; v.doubleValue = 3; return v }
    func updateNSView(_ v: NSLevelIndicator, context: Context) {}
}
struct Popup: NSViewRepresentable {
    func makeNSView(context: Context) -> NSPopUpButton { let v = NSPopUpButton(frame: .zero, pullsDown: false); v.addItem(withTitle: "Applied"); return v }
    func updateNSView(_ v: NSPopUpButton, context: Context) {}
}
struct Cell: View {
    @Bindable var model: Model
    let row: Row
    var picker: some View { Picker("Stage", selection: $model.pick) { ForEach(0..<8) { Text(choices[$0]).tag($0) } } }
    var body: some View {
        switch model.kind {
        case "picker": picker.labelsHidden()
        case "picker small": picker.labelsHidden().controlSize(.small)
        case "lazy popup": Popup()
        case "menu plain": Menu { picker.pickerStyle(.inline).labelsHidden() } label: { HStack { Text("Applied"); Image(systemName: "chevron.up.chevron.down") } }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        case "menu borderless": Menu("Applied") { picker.pickerStyle(.inline).labelsHidden() }.menuStyle(.button).buttonStyle(.borderless)
        case "menu borderlessButton": Menu("Applied") { picker.pickerStyle(.inline).labelsHidden() }.menuStyle(.borderlessButton)
        case "level": Level().frame(width: 68, height: 14)
        case "stars": HStack(spacing: 1) { ForEach(0..<5) { Image(systemName: $0 < 3 ? "star.fill" : "star").font(.caption) } }
        case "track": HStack(spacing: 2) { ForEach(0..<8) { RoundedRectangle(cornerRadius: 1).fill($0 < 3 ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).frame(width: 12, height: 10) } }
        case "button": Button("Details…") {}
        case "button borderless": Button("Details…") {}.buttonStyle(.borderless)
        case "button plain": Button("Details…") {}.buttonStyle(.plain)
        case "button link": Button("Details…") {}.buttonStyle(.link)
        case "button accessoryBar": Button("Details…") {}.buttonStyle(.accessoryBar)
        case "button bordered small": Button("Details…") {}.buttonStyle(.bordered).controlSize(.small)
        case "toggle": Toggle("On", isOn: $model.on).toggleStyle(.checkbox).labelsHidden()
        case "help": Text(row.name).help("Some help")
        case "link": Link("example.com", destination: URL(string: "https://example.com")!)
        default: Text(row.name)
        }
    }
}
struct Page: View {
    @Bindable var model: Model
    var body: some View {
        Table(model.rows) {
            TableColumn("Name") { Text($0.name) }
            TableColumn("One") { Cell(model: model, row: $0) }
            TableColumn("Two") { Cell(model: model, row: $0) }
        }
    }
}
@MainActor func settle(_ window: NSWindow) -> Double {
    let start = CFAbsoluteTimeGetCurrent()
    var last = start
    // Until a turn of the run loop has nothing more to do.
    while true {
        let turn = CFAbsoluteTimeGetCurrent()
        window.displayIfNeeded()
        while CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource {}
        CATransaction.flush()
        let now = CFAbsoluteTimeGetCurrent()
        if now - turn > 0.003 { last = now } else if now - last > 0.15 { break }
        if now - start > 60 { break }
    }
    return (last - start) * 1000
}
@MainActor func classes(_ view: NSView, _ found: inout [String: Int]) {
    found[String(describing: type(of: view)).prefix(60).description, default: 0] += 1
    for sub in view.subviews { classes(sub, &found) }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
MainActor.assumeIsolated {
    for loop in [true, false] {
        for kind in kinds {
            let model = Model()
            model.kind = kind
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Page(model: model))
            window.autorecalculatesKeyViewLoop = loop
            window.makeKeyAndOrderFront(nil)
            _ = settle(window)
            var times: [Double] = []
            for n in 1...4 {
                model.rows = (0..<150).map { Row(id: n * 1000 + $0) }
                times.append(settle(window))
            }
            var found: [String: Int] = [:]
            classes(window.contentView!, &found)
            let views = found.filter { !["NSTableRowView", "NSView"].contains($0.key) }.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) \($0.value)" }
            print(loop ? "auto" : "manual", kind.padding(toLength: 24, withPad: " ", startingAt: 0), times.map { String(format: "%.0f", $0) }.joined(separator: " "), "ms |", views.joined(separator: ", "))
            fflush(stdout)
            window.close()
        }
    }
}
