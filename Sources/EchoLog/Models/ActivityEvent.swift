import Foundation

public struct ActivityEvent: Identifiable, Hashable {
    public enum Kind: String {
        case started
        case paused
        case segmented
        case cleaned
        case deviceChanged
        case warning
    }

    public let id = UUID()
    public let timestamp: Date
    public let kind: Kind
    public let message: String

    public init(timestamp: Date = Date(), kind: Kind, message: String) {
        self.timestamp = timestamp
        self.kind = kind
        self.message = message
    }

    public var formattedTime: String {
        RecordingItem.exactTimeFormatter.string(from: timestamp)
    }

    public var symbolName: String {
        switch kind {
        case .started: return "record.circle.fill"
        case .paused: return "pause.circle.fill"
        case .segmented: return "scissors.circle.fill"
        case .cleaned: return "trash.circle.fill"
        case .deviceChanged: return "mic.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }
}
