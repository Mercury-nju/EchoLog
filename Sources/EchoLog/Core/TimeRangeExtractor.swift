import Foundation
import AVFoundation

public enum TimeRangeExtractError: LocalizedError {
    case invalidRange
    case noMatchingAudio
    case failedToCreateExportSession
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRange:
            return "结束时间必须晚于开始时间"
        case .noMatchingAudio:
            return "所选时间段内没有可用的录音内容"
        case .failedToCreateExportSession:
            return "无法创建音频导出会话"
        case .exportFailed(let reason):
            return "音频导出失败：\(reason)"
        }
    }
}

public struct TimeRangeCoverage {
    public let matchedSegments: [RecordingItem]
    public let coveredDuration: TimeInterval
    public let requestedDuration: TimeInterval
    public let includesActiveSegment: Bool
    public let transcriptEntries: [TranscriptEntry]

    public var hasGaps: Bool {
        requestedDuration - coveredDuration > 3.0
    }
}

public struct ExtractedClipResult: Identifiable {
    public let id = UUID()
    public let startDate: Date
    public let endDate: Date
    public let previewURL: URL
    public let actualDuration: TimeInterval
    public let fileSize: Int64
    public let segmentCount: Int
    public let hasGaps: Bool
    public let transcriptEntries: [TranscriptEntry]

    public var suggestedFileName: String {
        let day = RecordingItem.dayKeyFormatter.string(from: startDate)
        let s = Self.shortTimeFormatter.string(from: startDate)
        let e = Self.shortTimeFormatter.string(from: endDate)
        return "EchoLog_\(day)_\(s)-\(e).m4a"
    }

    public var formattedDuration: String {
        let total = Int(max(0, actualDuration))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    public var asRecordingItem: RecordingItem {
        RecordingItem(
            id: "extracted/\(id.uuidString)",
            url: previewURL,
            startDate: startDate,
            duration: actualDuration,
            fileSize: fileSize,
            isStarred: false,
            note: "摘取片段",
            microphoneName: "",
            isCurrentlyRecording: false
        )
    }

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH-mm-ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

public enum TimeRangeExtractor {
    /// Computes which existing recording segments overlap [startDate, endDate] without doing heavy export work.
    public static func analyzeCoverage(
        startDate: Date,
        endDate: Date,
        recordings: [RecordingItem],
        liveEntries: [TranscriptEntry] = []
    ) -> TimeRangeCoverage {
        guard endDate > startDate else {
            return TimeRangeCoverage(
                matchedSegments: [],
                coveredDuration: 0,
                requestedDuration: 0,
                includesActiveSegment: false,
                transcriptEntries: []
            )
        }

        let sorted = recordings.sorted { $0.startDate < $1.startDate }
        var matched: [RecordingItem] = []
        var totalCovered: TimeInterval = 0
        var includesActive = false
        var matchedTranscripts: [TranscriptEntry] = []

        for item in sorted {
            let itemEnd = item.isCurrentlyRecording ? max(Date(), item.endDate) : item.endDate
            let overlapStart = max(startDate, item.startDate)
            let overlapEnd = min(endDate, itemEnd)
            if overlapEnd > overlapStart {
                matched.append(item)
                totalCovered += overlapEnd.timeIntervalSince(overlapStart)
                if item.isCurrentlyRecording {
                    includesActive = true
                    matchedTranscripts.append(contentsOf: liveEntries.filter {
                        $0.timestamp >= startDate && $0.timestamp <= endDate
                    })
                } else {
                    let entries = TranscriptStorage.load(for: item.url).filter {
                        $0.timestamp >= startDate && $0.timestamp <= endDate
                    }
                    matchedTranscripts.append(contentsOf: entries)
                }
            }
        }

        matchedTranscripts.sort { $0.timestamp < $1.timestamp }

        return TimeRangeCoverage(
            matchedSegments: matched,
            coveredDuration: totalCovered,
            requestedDuration: endDate.timeIntervalSince(startDate),
            includesActiveSegment: includesActive,
            transcriptEntries: matchedTranscripts
        )
    }

    /// Trims and stitches all recording segments overlapping [startDate, endDate] into a single clean .m4a file.
    public static func extract(
        startDate: Date,
        endDate: Date,
        recordings: [RecordingItem],
        outputDirectory: URL
    ) async throws -> ExtractedClipResult {
        guard endDate > startDate else {
            throw TimeRangeExtractError.invalidRange
        }

        let candidates = recordings
            .filter { !$0.isCurrentlyRecording }
            .sorted { $0.startDate < $1.startDate }

        let composition = AVMutableComposition()
        guard let compositionAudioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw TimeRangeExtractError.failedToCreateExportSession
        }

        var cursor = CMTime.zero
        var usedSegmentCount = 0
        var matchedTranscripts: [TranscriptEntry] = []

        for item in candidates {
            let asset = AVURLAsset(url: item.url)
            guard let cmDuration = try? await asset.load(.duration),
                  cmDuration.isNumeric,
                  cmDuration.seconds.isFinite,
                  cmDuration.seconds > 0.05 else {
                continue
            }

            let assetDuration = cmDuration.seconds
            let segStart = item.startDate
            let segEnd = segStart.addingTimeInterval(assetDuration)

            let overlapStart = max(startDate, segStart)
            let overlapEnd = min(endDate, segEnd)
            guard overlapEnd.timeIntervalSince(overlapStart) > 0.05 else {
                continue
            }

            let tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard let sourceTrack = tracks.first else { continue }

            let trimStartSec = max(0, overlapStart.timeIntervalSince(segStart))
            let trimDurationSec = min(assetDuration - trimStartSec, overlapEnd.timeIntervalSince(overlapStart))
            guard trimDurationSec > 0.05 else { continue }

            let timeRange = CMTimeRange(
                start: CMTime(seconds: trimStartSec, preferredTimescale: 600),
                duration: CMTime(seconds: trimDurationSec, preferredTimescale: 600)
            )

            try compositionAudioTrack.insertTimeRange(timeRange, of: sourceTrack, at: cursor)
            cursor = CMTimeAdd(cursor, timeRange.duration)
            usedSegmentCount += 1

            let entries = TranscriptStorage.load(for: item.url).filter {
                $0.timestamp >= startDate && $0.timestamp <= endDate
            }
            matchedTranscripts.append(contentsOf: entries)
        }

        guard usedSegmentCount > 0, cursor.seconds > 0.05 else {
            throw TimeRangeExtractError.noMatchingAudio
        }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let previewURL = outputDirectory.appendingPathComponent("clip_\(UUID().uuidString.prefix(8)).m4a")
        if FileManager.default.fileExists(atPath: previewURL.path) {
            try? FileManager.default.removeItem(at: previewURL)
        }

        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw TimeRangeExtractError.failedToCreateExportSession
        }

        exportSession.outputURL = previewURL
        exportSession.outputFileType = .m4a

        await exportSession.export()

        if exportSession.status != .completed {
            let errMsg = exportSession.error?.localizedDescription ?? "状态码 \(exportSession.status.rawValue)"
            throw TimeRangeExtractError.exportFailed(errMsg)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: previewURL.path)
        let fileSize = (attrs?[.size] as? Int64) ?? 0
        let actualDuration = cursor.seconds
        let requestedDuration = endDate.timeIntervalSince(startDate)

        matchedTranscripts.sort { $0.timestamp < $1.timestamp }

        return ExtractedClipResult(
            startDate: startDate,
            endDate: endDate,
            previewURL: previewURL,
            actualDuration: actualDuration,
            fileSize: fileSize,
            segmentCount: usedSegmentCount,
            hasGaps: (requestedDuration - actualDuration) > 3.0,
            transcriptEntries: matchedTranscripts
        )
    }

    public static func cleanupPreviewDirectory(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }
}
