import AppKit

/// Writes down each time the window can't answer for a moment, for speed_test.sh. It's off unless CV_SCOUT_STALLS is set.
@MainActor
enum Stalls {
    /// Two frames of a 60 Hz screen, in milliseconds.
    private static let shortest = 33.0
    private static var began: CFAbsoluteTime?

    static func watch() {
        guard ProcessInfo.processInfo.environment["CV_SCOUT_STALLS"] != nil else { return }
        // The first thing after waiting and the last one before it, so drawing the window counts too.
        observe(.afterWaiting, order: .min) { began = CFAbsoluteTimeGetCurrent() }
        observe(.beforeWaiting, order: .max) {
            guard let start = began else { return }
            began = nil
            let held = (CFAbsoluteTimeGetCurrent() - start) * 1000
            if held >= shortest { Log.write("The window was held up for \(Int(held)) ms") }
        }
    }

    private static func observe(_ moment: CFRunLoopActivity, order: CFIndex, _ act: @escaping @MainActor () -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) { _, _ in MainActor.assumeIsolated { act() } }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}
