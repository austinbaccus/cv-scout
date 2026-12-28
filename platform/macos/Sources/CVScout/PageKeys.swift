import AppKit
import SwiftUI

extension View {
    /// Hears the keys pressed anywhere in this view's window, whatever was clicked last. Not while the user types in a field,
    /// answers a dialog or uses a shortcut. `press` says if it used the key, and the window gets the others.
    func onPageKey(_ press: @escaping (NSEvent) -> Bool) -> some View { background(PageKeys(press: press)) }
}

/// Takes the cursor out of the field the user typed in, so that keys go to the page again.
@MainActor func stopTyping() { NSApp.keyWindow?.makeFirstResponder(nil) }

private struct PageKeys: NSViewRepresentable {
    let press: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.press = press }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }

    final class Listener: NSView {
        var press: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                    event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                    (window.firstResponder as? NSText)?.isEditable != true
                else { return event }
                return self.press(event) ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// It only listens, so clicks go to what is under it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
