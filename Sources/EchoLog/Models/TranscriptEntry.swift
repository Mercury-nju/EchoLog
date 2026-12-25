import Foundation

public enum TranscriptionLocaleOption: String, CaseIterable, Identifiable, Codable {
    case zhCN = "zh-CN"
    case enUS = "en-US"
    case zhHK = "zh-HK"
    case zhTW = "zh-TW"
    case jaJP = "ja-JP"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zhCN: return "简体中文（普通话）"
        case .enUS: return "English (US)"
        case .zhHK: return "粤语（香港）"
        case .zhTW: return "繁體中文（台灣）"
        case .jaJP: return "日本語"
        }
    }
}

public struct TranscriptEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let offsetSeconds: TimeInterval
    public let text: String

    public init(id: UUID = UUID(), timestamp: Date, offsetSeconds: TimeInterval, text: String) {
        self.id = id
        self.timestamp = timestamp
        self.offsetSeconds = offsetSeconds
        self.text = text
    }

    public var formattedTime: String {
        RecordingItem.exactTimeFormatter.string(from: timestamp)
    }
}

public enum TranscriptStorage {
    public static func transcriptURL(for audioURL: URL) -> URL {
        audioURL.deletingPathExtension().appendingPathExtension("transcript.json")
    }

    public static func load(for audioURL: URL) -> [TranscriptEntry] {
        let url = transcriptURL(for: audioURL)
        guard let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([TranscriptEntry].self, from: data) else {
            return []
        }
        return entries
    }

    public static func save(_ entries: [TranscriptEntry], for audioURL: URL) {
        let url = transcriptURL(for: audioURL)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func remove(for audioURL: URL) {
        let url = transcriptURL(for: audioURL)
        try? FileManager.default.removeItem(at: url)
    }

    public static func plainTextSummary(for audioURL: URL) -> String {
        let entries = load(for: audioURL)
        return entries.map(\.text).joined(separator: " ")
    }
}
