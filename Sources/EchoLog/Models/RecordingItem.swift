import Foundation

public struct RecordingMetadata: Codable, Equatable {
    public var isStarred: Bool = false
    public var note: String = ""
    public var microphoneName: String = ""

    public init(isStarred: Bool = false, note: String = "", microphoneName: String = "") {
        self.isStarred = isStarred
        self.note = note
        self.microphoneName = microphoneName
    }
}

public struct RecordingItem: Identifiable, Hashable {
    public let id: String            // Relative path from storage root, e.g. "2026-12-25/2026-12-25_14-00-00.m4a"
    public let url: URL
    public let startDate: Date
    public let duration: TimeInterval
    public let fileSize: Int64
    public var isStarred: Bool
    public var note: String
    public var microphoneName: String
    public var isCurrentlyRecording: Bool
    public var transcriptCount: Int = 0
    public var transcriptText: String = ""

    public var endDate: Date {
        startDate.addingTimeInterval(max(0, duration))
    }

    public var dayKey: String {
        Self.dayKeyFormatter.string(from: startDate)
    }

    public var timeRangeLabel: String {
        let start = Self.timeFormatter.string(from: startDate)
        if isCurrentlyRecording {
            return "\(start) - 录制中"
        }
        let end = Self.timeFormatter.string(from: endDate)
        return "\(start) - \(end)"
    }

    public var formattedDuration: String {
        let totalSeconds = Int(max(0, duration))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    public static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public static let fileTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public static let exactTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

public struct RecordingDayGroup: Identifiable, Hashable {
    public let id: String   // YYYY-MM-DD
    public let date: Date
    public let items: [RecordingItem]

    public var totalDuration: TimeInterval {
        items.reduce(0) { $0 + $1.duration }
    }

    public var totalSize: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }

    public var displayTitle: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "今天"
        } else if calendar.isDateInYesterday(date) {
            return "昨天"
        } else {
            return Self.displayDateFormatter.string(from: date)
        }
    }

    public var subtitle: String {
        Self.weekdayFormatter.string(from: date)
    }

    public var formattedTotalDuration: String {
        let totalMinutes = Int(totalDuration / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours)小时\(minutes)分"
        } else if minutes > 0 {
            return "\(minutes)分钟"
        } else {
            return "\(Int(totalDuration))秒"
        }
    }

    private static let displayDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd EEEE"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()
}

public final class MetadataStore {
    private let fileURL: URL
    private var entries: [String: RecordingMetadata] = [:]
    private let queue = DispatchQueue(label: "com.echolog.metadatastore", qos: .utility)

    public init(storageDirectory: URL) {
        self.fileURL = storageDirectory.appendingPathComponent(".echolog_metadata.json")
        load()
    }

    private func load() {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL),
                  let decoded = try? JSONDecoder().decode([String: RecordingMetadata].self, from: data) else {
                entries = [:]
                return
            }
            entries = decoded
        }
    }

    private func saveLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func metadata(for id: String) -> RecordingMetadata {
        queue.sync {
            entries[id] ?? RecordingMetadata()
        }
    }

    public func update(id: String, mutate: (inout RecordingMetadata) -> Void) {
        queue.sync {
            var meta = entries[id] ?? RecordingMetadata()
            mutate(&meta)
            entries[id] = meta
            saveLocked()
        }
    }

    public func remove(id: String) {
        queue.sync {
            entries.removeValue(forKey: id)
            saveLocked()
        }
    }

    public func pruneMissing(validIDs: Set<String>) {
        queue.sync {
            let before = entries.count
            entries = entries.filter { validIDs.contains($0.key) }
            if entries.count != before {
                saveLocked()
            }
        }
    }

    public func starredIDs() -> Set<String> {
        queue.sync {
            Set(entries.compactMap { $0.value.isStarred ? $0.key : nil })
        }
    }
}
