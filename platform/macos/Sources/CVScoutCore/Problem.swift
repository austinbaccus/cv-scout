import Foundation

/// Why something can't be done. The message is written for the person or the agent who asked.
public enum Problem: LocalizedError, Equatable {
    case notFound(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let message), .invalid(let message): message
        }
    }
}
