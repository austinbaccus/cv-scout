import CVScoutCore
import GRDB
import SwiftUI

/// Something read from the database, which is read again each time that data changes.
@MainActor @Observable
final class Live<Value: Sendable> {
    private(set) var value: Value?
    private(set) var problem: String?

    /// Goes on until the task is cancelled, such as when the page closes.
    func follow(_ store: Store, _ read: @escaping @Sendable (Database) throws -> Value) async {
        do {
            for try await new in ValueObservation.tracking(read).values(in: store.database) {
                value = new
                problem = nil
            }
        } catch is CancellationError {
        } catch {
            Log.write("A page can't read its data", error)
            problem = error.localizedDescription
        }
    }
}

/// Something the user started, that takes a moment and can fail.
@MainActor @Observable
final class Action {
    private(set) var isBusy = false
    var problem: String?

    /// Does the work without holding up the window. nil if it failed, and then `problem` says why.
    func run<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async -> Result? {
        guard !isBusy else { return nil }
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            return try await Task.detached(priority: .userInitiated, operation: work).value
        } catch {
            Log.write("Something the user started failed", error)
            problem = error.localizedDescription
            return nil
        }
    }
}

struct ProblemText: View {
    let text: String

    var body: some View {
        Text(text).font(.mono(12)).lineSpacing(3).foregroundStyle(Color.danger).padding(12)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.danger)).textSelection(.enabled)
    }
}

/// A page that scrolls, with its parts below each other.
struct ScrollingPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(24).frame(maxWidth: 1440).frame(maxWidth: .infinity)
        }
    }
}
