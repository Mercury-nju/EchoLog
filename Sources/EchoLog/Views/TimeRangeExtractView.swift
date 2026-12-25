import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct TimeRangeExtractView: View {
    @ObservedObject public var coordinator: RecordingCoordinator
    @ObservedObject public var retention: RetentionManager
    @ObservedObject public var player: AudioPlayerController
    @ObservedObject public var transcriber: LiveTranscriber

    @State private var startDate: Date = Date().addingTimeInterval(-15 * 60)
    @State private var endDate: Date = Date()
    @State private var isExtracting: Bool = false
    @State private var errorMessage: String?
    @State private var result: ExtractedClipResult?
    @State private var savedURL: URL?
    @State private var copiedTranscript: Bool = false

    private let quickPresets: [(label: String, minutes: Int)] = [
        ("最近 5 分钟", 5),
        ("最近 15 分钟", 15),
        ("最近 30 分钟", 30),
        ("最近 1 小时", 60)
    ]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection
                rangeSelectorCard
                if let errorMessage {
                    errorBanner(errorMessage)
                }
                if let result {
                    resultCard(result)
                }
            }
            .padding(24)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            coordinator.refreshLibrary()
            let now = Date()
            if endDate > now || now.timeIntervalSince(endDate) > 3600 {
                endDate = now
                startDate = now.addingTimeInterval(-15 * 60)
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("时间段回溯摘取")
                .font(.system(size: 20, weight: .bold))
            Text("输入任意起止时间，自动跨越小时分段精准裁剪并无缝拼接成一段独立音频（支持实时提取刚刚说的话）")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
    }

    private var rangeSelectorCard: some View {
        let coverage = TimeRangeExtractor.analyzeCoverage(
            startDate: startDate,
            endDate: endDate,
            recordings: retention.allRecordings,
            liveEntries: transcriber.currentEntries
        )

        return VStack(alignment: .leading, spacing: 16) {
            // Quick Presets
            HStack(spacing: 8) {
                Text("快捷回溯：")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)

                ForEach(quickPresets, id: \.minutes) { preset in
                    Button(preset.label) {
                        let now = Date()
                        endDate = now
                        startDate = now.addingTimeInterval(-TimeInterval(preset.minutes * 60))
                        errorMessage = nil
                    }
                    .controlSize(.small)
                }
                Spacer()
            }

            Divider()

            // Start & End DatePickers
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("开始时间")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    DatePicker(
                        "",
                        selection: $startDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .datePickerStyle(.field)
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 18)

                VStack(alignment: .leading, spacing: 6) {
                    Text("结束时间")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    DatePicker(
                        "",
                        selection: $endDate,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    .datePickerStyle(.field)
                }

                Spacer()

                Button("设为现在") {
                    endDate = Date()
                }
                .controlSize(.small)
                .padding(.top, 18)
            }

            // Real-time Coverage Summary
            HStack(spacing: 10) {
                if endDate <= startDate {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("结束时间需要晚于开始时间")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                } else if coverage.matchedSegments.isEmpty {
                    Image(systemName: "waveform.slash")
                        .foregroundStyle(.secondary)
                    Text("该时间段内暂无录音记录（可能处于休眠、锁屏或超出 7 天保留期）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("命中 \(coverage.matchedSegments.count) 个分段 · 可提取约 \(formatDuration(coverage.coveredDuration))")
                        .font(.system(size: 12, weight: .medium))

                    if coverage.includesActiveSegment {
                        Text("（含当前正在录制的分段，提取时自动无缝落盘）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    } else if coverage.hasGaps {
                        Text("（中间含休眠/暂停空白，将自动无缝拼接有效录音）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }
            .padding(10)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))

            // Primary Action
            HStack {
                Button {
                    performExtract()
                } label: {
                    HStack(spacing: 6) {
                        if isExtracting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "scissors")
                        }
                        Text(isExtracting ? "正在精准裁剪与拼接…" : "提取该时间段音频")
                    }
                    .frame(minWidth: 160)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isExtracting || endDate <= startDate || coverage.matchedSegments.isEmpty)

                if let earliest = retention.allRecordings.last?.startDate {
                    Spacer()
                    Text("当前可回溯最早时间：\(formatFullDateTime(earliest))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12.5))
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private func resultCard(_ clip: ExtractedClipResult) -> some View {
        let clipItem = clip.asRecordingItem
        let isPlayingThis = (player.currentItem?.url == clip.previewURL && player.isPlaying)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button {
                    player.togglePlay(item: clipItem)
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 40, height: 40)
                        Image(systemName: isPlayingThis ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    Text("已提取：\(formatFullDateTime(clip.startDate)) → \(RecordingItem.exactTimeFormatter.string(from: clip.endDate))")
                        .font(.system(size: 14, weight: .semibold))

                    HStack(spacing: 10) {
                        Label("实际时长 \(clip.formattedDuration)", systemImage: "timer")
                        Label(clip.formattedSize, systemImage: "doc")
                        Label("拼接自 \(clip.segmentCount) 个分段", systemImage: "square.stack.3d.up")
                        if clip.hasGaps {
                            Text("· 已自动跳过中间休眠空白")
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        exportClip(clip)
                    } label: {
                        Label("保存音频 (.m4a)…", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                    if let savedURL {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                        } label: {
                            Label("在 Finder 中显示", systemImage: "folder")
                        }
                        .controlSize(.regular)
                    }
                }
            }

            if let savedURL {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 12))
                    Text("已保存到：\(savedURL.path)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if !clip.transcriptEntries.isEmpty {
                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("该时间段同步摘取的转写文字（\(clip.transcriptEntries.count) 条）", systemImage: "text.alignleft")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            copyTranscript(clip.transcriptEntries)
                        } label: {
                            Label(copiedTranscript ? "已复制" : "复制文字", systemImage: copiedTranscript ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11.5))
                        }
                        .controlSize(.small)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(clip.transcriptEntries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.formattedTime)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                Text(entry.text)
                                    .font(.system(size: 12.5))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
    }

    private func performExtract() {
        isExtracting = true
        errorMessage = nil
        savedURL = nil

        let queryStart = startDate
        let queryEnd = endDate

        Task {
            do {
                let extracted = try await coordinator.extractAudio(from: queryStart, to: queryEnd)
                await MainActor.run {
                    self.result = extracted
                    self.isExtracting = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isExtracting = false
                }
            }
        }
    }

    private func exportClip(_ clip: ExtractedClipResult) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = clip.suggestedFileName
        panel.allowedContentTypes = [.mpeg4Audio]
        panel.canCreateDirectories = true
        panel.prompt = "保存音频"

        if panel.runModal() == .OK, let targetURL = panel.url {
            do {
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.removeItem(at: targetURL)
                }
                try FileManager.default.copyItem(at: clip.previewURL, to: targetURL)
                savedURL = targetURL
            } catch {
                errorMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    private func copyTranscript(_ entries: [TranscriptEntry]) {
        let text = entries.map { "[\($0.formattedTime)] \($0.text)" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedTranscript = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedTranscript = false
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return "\(h)小时\(m)分\(s)秒"
        } else if m > 0 {
            return "\(m)分\(s)秒"
        }
        return "\(s)秒"
    }

    private func formatFullDateTime(_ date: Date) -> String {
        let day = RecordingItem.dayKeyFormatter.string(from: date)
        let time = RecordingItem.exactTimeFormatter.string(from: date)
        return "\(day) \(time)"
    }
}
