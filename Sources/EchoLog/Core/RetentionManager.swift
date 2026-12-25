import Foundation
import AVFoundation
import AppKit
import Combine

public struct CleanupResult {
    public let deletedCount: Int
    public let freedBytes: Int64
}

@MainActor
public final class RetentionManager: ObservableObject {
    @Published public private(set) var dayGroups: [RecordingDayGroup] = []
    @Published public private(set) var allRecordings: [RecordingItem] = []
    @Published public private(set) var totalDiskUsageBytes: Int64 = 0
    @Published public private(set) var totalRecordingCount: Int = 0
    @Published public private(set) var starredCount: Int = 0
    @Published public private(set) var lastCleanupDate: Date?

    private var storageDirectory: URL
    private var metadataStore: MetadataStore
    private var durationCache: [String: (size: Int64, duration: TimeInterval)] = [:]

    public init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        self.metadataStore = MetadataStore(storageDirectory: storageDirectory)
        ensureStorageDirectoryExists()
    }

    public func updateStorageDirectory(_ newDirectory: URL) {
        guard newDirectory != storageDirectory else { return }
        storageDirectory = newDirectory
        metadataStore = MetadataStore(storageDirectory: newDirectory)
        durationCache.removeAll()
        ensureStorageDirectoryExists()
    }

    public func ensureStorageDirectoryExists() {
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
    }

    public func nextOutputURL(for date: Date = Date()) -> (url: URL, relativeID: String) {
        let dayFolder = RecordingItem.dayKeyFormatter.string(from: date)
        let timestamp = RecordingItem.fileTimestampFormatter.string(from: date)
        let folderURL = storageDirectory.appendingPathComponent(dayFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        var fileName = "\(timestamp).m4a"
        var fileURL = folderURL.appendingPathComponent(fileName)
        var counter = 1
        while FileManager.default.fileExists(atPath: fileURL.path) {
            fileName = "\(timestamp)_\(counter).m4a"
            fileURL = folderURL.appendingPathComponent(fileName)
            counter += 1
        }
        let relativeID = "\(dayFolder)/\(fileName)"
        return (fileURL, relativeID)
    }

    public func recordMicrophoneMetadata(relativeID: String, microphoneName: String) {
        metadataStore.update(id: relativeID) { meta in
            meta.microphoneName = microphoneName
        }
    }

    public func refreshLibrary(activeFileURL: URL? = nil, activeElapsed: TimeInterval = 0) async {
        ensureStorageDirectoryExists()
        let rootDir = storageDirectory
        let store = metadataStore
        let cacheSnapshot = durationCache

        let scanResult = await Task.detached(priority: .utility) { () -> ([RecordingItem], [String: (size: Int64, duration: TimeInterval)]) in
            let fm = FileManager.default
            var items: [RecordingItem] = []
            var updatedCache = cacheSnapshot

            guard let dayDirs = try? fm.contentsOfDirectory(
                at: rootDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                return ([], updatedCache)
            }

            for dirURL in dayDirs {
                let isDir = (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }

                guard let files = try? fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    continue
                }

                for fileURL in files where fileURL.pathExtension.lowercased() == "m4a" {
                    let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
                    let fileSize = Int64(values?.fileSize ?? 0)
                    let relativeID = "\(dirURL.lastPathComponent)/\(fileURL.lastPathComponent)"
                    let isCurrent = (activeFileURL != nil && fileURL.standardizedFileURL == activeFileURL?.standardizedFileURL)

                    // Skip zero-byte orphan files that aren't currently recording
                    if !isCurrent && fileSize == 0 {
                        continue
                    }

                    let startDate = Self.parseStartDate(from: fileURL, fallback: values?.creationDate ?? values?.contentModificationDate ?? Date())

                    let duration: TimeInterval
                    if isCurrent {
                        duration = activeElapsed
                    } else if let cached = updatedCache[relativeID], cached.size == fileSize {
                        duration = cached.duration
                    } else {
                        let asset = AVURLAsset(url: fileURL)
                        let loadedDuration: TimeInterval
                        if let cmDuration = try? await asset.load(.duration), cmDuration.isNumeric, cmDuration.seconds.isFinite {
                            loadedDuration = max(0, cmDuration.seconds)
                        } else {
                            let modDate = values?.contentModificationDate ?? startDate
                            loadedDuration = max(0, modDate.timeIntervalSince(startDate))
                        }
                        updatedCache[relativeID] = (size: fileSize, duration: loadedDuration)
                        duration = loadedDuration
                    }

                    let meta = store.metadata(for: relativeID)
                    let transcriptEntries = TranscriptStorage.load(for: fileURL)
                    let transcriptText = transcriptEntries.map(\.text).joined(separator: " ")
                    items.append(RecordingItem(
                        id: relativeID,
                        url: fileURL,
                        startDate: startDate,
                        duration: duration,
                        fileSize: fileSize,
                        isStarred: meta.isStarred,
                        note: meta.note,
                        microphoneName: meta.microphoneName,
                        isCurrentlyRecording: isCurrent,
                        transcriptCount: transcriptEntries.count,
                        transcriptText: transcriptText
                    ))
                }
            }

            items.sort { $0.startDate > $1.startDate }
            return (items, updatedCache)
        }.value

        let items = scanResult.0
        durationCache = scanResult.1

        // Group by YYYY-MM-DD
        let groupedDict = Dictionary(grouping: items, by: { $0.dayKey })
        let groups: [RecordingDayGroup] = groupedDict.compactMap { key, groupItems in
            let sorted = groupItems.sorted { $0.startDate > $1.startDate }
            let date = RecordingItem.dayKeyFormatter.date(from: key) ?? sorted.first?.startDate ?? Date()
            return RecordingDayGroup(id: key, date: date, items: sorted)
        }.sorted { $0.id > $1.id }

        self.allRecordings = items
        self.dayGroups = groups
        self.totalDiskUsageBytes = items.reduce(0) { $0 + $1.fileSize }
        self.totalRecordingCount = items.count
        self.starredCount = items.filter(\.isStarred).count
    }

    public func performCleanup(
        retentionDays: Int,
        protectStarred: Bool,
        activeFileURL: URL?
    ) -> CleanupResult {
        ensureStorageDirectoryExists()
        let fm = FileManager.default
        let cutoffDate = Date().addingTimeInterval(-Double(max(1, retentionDays)) * 86_400.0)
        let starredIDs = protectStarred ? metadataStore.starredIDs() : Set<String>()

        var deletedCount = 0
        var freedBytes: Int64 = 0
        var survivingIDs = Set<String>()

        guard let dayDirs = try? fm.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return CleanupResult(deletedCount: 0, freedBytes: 0)
        }

        for dirURL in dayDirs {
            let isDir = (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }

            guard let files = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for fileURL in files where fileURL.pathExtension.lowercased() == "m4a" {
                let relativeID = "\(dirURL.lastPathComponent)/\(fileURL.lastPathComponent)"
                let isCurrent = (activeFileURL != nil && fileURL.standardizedFileURL == activeFileURL?.standardizedFileURL)
                if isCurrent {
                    survivingIDs.insert(relativeID)
                    continue
                }

                let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
                let fileSize = Int64(values?.fileSize ?? 0)
                let fileDate = Self.parseStartDate(from: fileURL, fallback: values?.creationDate ?? values?.contentModificationDate ?? Date())

                if fileDate < cutoffDate && !starredIDs.contains(relativeID) {
                    do {
                        try fm.removeItem(at: fileURL)
                        TranscriptStorage.remove(for: fileURL)
                        deletedCount += 1
                        freedBytes += fileSize
                        durationCache.removeValue(forKey: relativeID)
                        metadataStore.remove(id: relativeID)
                    } catch {
                        survivingIDs.insert(relativeID)
                    }
                } else {
                    survivingIDs.insert(relativeID)
                }
            }

            // Remove empty date folders
            if let remaining = try? fm.contentsOfDirectory(atPath: dirURL.path), remaining.isEmpty {
                try? fm.removeItem(at: dirURL)
            }
        }

        metadataStore.pruneMissing(validIDs: survivingIDs)
        lastCleanupDate = Date()
        return CleanupResult(deletedCount: deletedCount, freedBytes: freedBytes)
    }

    public func toggleStar(for item: RecordingItem) {
        metadataStore.update(id: item.id) { meta in
            meta.isStarred.toggle()
        }
    }

    public func updateNote(for item: RecordingItem, note: String) {
        metadataStore.update(id: item.id) { meta in
            meta.note = note
        }
    }

    public func deleteRecording(_ item: RecordingItem) throws {
        try FileManager.default.removeItem(at: item.url)
        TranscriptStorage.remove(for: item.url)
        durationCache.removeValue(forKey: item.id)
        metadataStore.remove(id: item.id)

        let parentDir = item.url.deletingLastPathComponent()
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: parentDir.path), remaining.isEmpty {
            try? FileManager.default.removeItem(at: parentDir)
        }
    }

    public func revealInFinder(_ item: RecordingItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    public func openStorageFolder() {
        ensureStorageDirectoryExists()
        NSWorkspace.shared.open(storageDirectory)
    }

    public var formattedTotalDiskUsage: String {
        ByteCountFormatter.string(fromByteCount: totalDiskUsageBytes, countStyle: .file)
    }

    nonisolated private static func parseStartDate(from url: URL, fallback: Date) -> Date {
        let baseName = url.deletingPathExtension().lastPathComponent
        // Handle optional suffix like "2026-12-25_14-00-00_1"
        let prefix = String(baseName.prefix(19))
        if let parsed = RecordingItem.fileTimestampFormatter.date(from: prefix) {
            return parsed
        }
        return fallback
    }
}
