import AppKit

/// Writes down each time the window can't answer for a moment, and how smoothly it resizes, for speed_test.sh. It's off unless CV_SCOUT_STALLS is set.
@MainActor
enum Stalls {
    /// Two frames of a 60 Hz screen, in milliseconds.
    private static let shortest = 33.0
    private static var began: CFAbsoluteTime?
    /// When the window got each of its sizes while the user drags its edge.
    private static var sizes: [CFAbsoluteTime] = []
    /// How long the main thread had worked by then, in nanoseconds. It leaves out waiting for the screen, which takes most of a step on
    /// a build server.
    private static var worked: UInt64 = 0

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
        follow(NSWindow.willStartLiveResizeNotification) { (sizes, worked) = ([], clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) }
        follow(NSWindow.didResizeNotification) { sizes.append(CFAbsoluteTimeGetCurrent()) }
        follow(NSWindow.didEndLiveResizeNotification) {
            let steps = zip(sizes.dropFirst(), sizes).map { ($0 - $1) * 1000 }.sorted()
            guard let longest = steps.last else { return }
            let work = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - worked) / 1_000_000 / Double(sizes.count)
            Log.write("The window resized in \(steps.count) steps: \(Int(work)) ms of work each, usually \(Int(steps[steps.count / 2])) ms, longest \(Int(longest)) ms")
        }
    }

    private static func follow(_ name: Notification.Name, _ act: @escaping @MainActor () -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in MainActor.assumeIsolated { act() } }
    }

    private static func observe(_ moment: CFRunLoopActivity, order: CFIndex, _ act: @escaping @MainActor () -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) { _, _ in MainActor.assumeIsolated { act() } }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}

let without = ProcessInfo.processInfo.environment["CV_SCOUT_WITHOUT"] ?? ""
