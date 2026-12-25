import SwiftUI

public struct MenuBarPopoverView: View {
    @ObservedObject public var coordinator: RecordingCoordinator
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var retention: RetentionManager
    @ObservedObject public var player: AudioPlayerController
    @ObservedObject public var transcriber: LiveTranscriber

    public let onOpenLibrary: () -> Void
    public let onOpenLiveTranscript: () -> Void
    public let onOpenTimeRangeExtract: () -> Void
    public let onToggleFloatingCaption: () -> Void
    public let onOpenSettings: () -> Void
    public let onQuit: () -> Void

    public var body: some View {
        VStack(spacing: 0) {
            // Header Status Card
            statusCard
                .padding(14)

            Divider()

            // Live Transcription Preview
            liveTranscriptSection
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            // Quick Automation Toggle & Actions
            controlsSection
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            // Storage & Retention Bar
            storageSummarySection
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            // Recent Recordings
            recentRecordingsSection
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            // Footer Action Bar
            footerBar
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(width: 344)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                statusBadge

                VStack(alignment: .leading, spacing: 2) {
                    Text(coordinator.state.statusTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text(coordinator.activeMicrophoneName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if coordinator.state.isRecording {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(formatElapsed(coordinator.currentSegmentElapsed))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.red)
                        if let nextDate = coordinator.nextSegmentDate {
                            Text("下段 \(RecordingItem.timeFormatter.string(from: nextDate))")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if case .permissionRequired = coordinator.state {
                HStack(spacing: 8) {
                    Text("请授予定时麦克风权限以开启全自动录音")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("前往授权") {
                        coordinator.openMicrophoneSystemSettings()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    Button("重试") {
                        coordinator.recheckPermissionAndStart()
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else {
                HStack(spacing: 10) {
                    LevelMeterView(
                        meter: coordinator.audioMeter,
                        isRecording: coordinator.state.isRecording,
                        barCount: 22
                    )
                    Spacer()
                    Text(coordinator.state.isRecording ? "每\(settings.segmentDurationMinutes)分钟自动分段" : "唤醒/解锁后自动恢复")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var statusBadge: some View {
        ZStack {
            Circle()
                .fill(statusColor.opacity(0.16))
                .frame(width: 34, height: 34)

            Image(systemName: statusSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(statusColor)
        }
    }

    private var statusColor: Color {
        switch coordinator.state {
        case .recording: return .red
        case .autoPaused: return .blue
        case .manuallyPaused: return .orange
        case .autoModeOff: return .secondary
        case .permissionRequired, .error: return .orange
        }
    }

    private var statusSymbol: String {
        switch coordinator.state {
        case .recording: return "waveform"
        case .autoPaused: return "moon.zzz.fill"
        case .manuallyPaused: return "pause.fill"
        case .autoModeOff: return "power"
        case .permissionRequired: return "mic.slash.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var liveTranscriptSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "captions.bubble.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(settings.liveTranscriptionEnabled ? Color.accentColor : Color.secondary)
                Text("实时转录")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    onToggleFloatingCaption()
                } label: {
                    Label("悬浮字幕", systemImage: "macwindow.on.rectangle")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.link)

                Button("全文") {
                    onOpenLiveTranscript()
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
            }

            if !settings.liveTranscriptionEnabled {
                HStack {
                    Text("实时文字转录已关闭")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("开启") {
                        settings.liveTranscriptionEnabled = true
                    }
                    .controlSize(.mini)
                }
            } else if transcriber.permissionState == .denied || transcriber.permissionState == .notDetermined {
                HStack(spacing: 6) {
                    Text("需授予「语音识别」权限")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("去授权") {
                        coordinator.openSpeechRecognitionSystemSettings()
                    }
                    .controlSize(.mini)
                    Button("重试") {
                        coordinator.recheckSpeechPermissionAndStart()
                    }
                    .controlSize(.mini)
                }
                .padding(7)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            let latestCommitted = Array(transcriber.currentEntries.suffix(3))
                            if latestCommitted.isEmpty && transcriber.livePartialText.isEmpty {
                                Text(coordinator.state.isRecording ? "正在聆听，开口说话即可实时出字…" : "录音恢复后自动实时转文字")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ForEach(latestCommitted) { entry in
                                    Text(entry.text)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id(entry.id)
                                }
                                if !transcriber.livePartialText.isEmpty {
                                    Text(transcriber.livePartialText)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .id("POPOVER_PARTIAL")
                                }
                            }
                            Color.clear.frame(height: 1).id("POPOVER_BOTTOM")
                        }
                    }
                    .frame(height: 68)
                    .onChange(of: transcriber.currentEntries.count) { _, _ in
                        proxy.scrollTo("POPOVER_BOTTOM", anchor: .bottom)
                    }
                    .onChange(of: transcriber.livePartialText) { _, _ in
                        proxy.scrollTo("POPOVER_BOTTOM", anchor: .bottom)
                    }
                }
                .padding(8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                .onTapGesture {
                    onOpenLiveTranscript()
                }
            }
        }
    }

    private var controlsSection: some View {
        VStack(spacing: 9) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("全自动触发模式")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("工作自动录 · 休眠/合盖/锁屏自动停")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $settings.autoRecordEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            if settings.autoRecordEnabled && coordinator.hasMicrophonePermission {
                HStack(spacing: 8) {
                    Button {
                        coordinator.toggleManualPause()
                    } label: {
                        Label(
                            coordinator.isManuallyPaused ? "恢复自动录音" : "临时暂停",
                            systemImage: coordinator.isManuallyPaused ? "play.fill" : "pause.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)

                    Button {
                        coordinator.splitSegmentNow()
                    } label: {
                        Label("立即分段", systemImage: "scissors")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.regular)
                    .disabled(!coordinator.state.isRecording)
                }
            }
        }
    }

    private var storageSummarySection: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive.fill")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text("保留近 \(settings.retentionDays) 天")
                .font(.system(size: 11.5, weight: .medium))
            Text("·")
                .foregroundStyle(.tertiary)
            Text("\(retention.totalRecordingCount) 段")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Text("·")
                .foregroundStyle(.tertiary)
            Text(retention.formattedTotalDiskUsage)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Button("查看全部") {
                onOpenLibrary()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
    }

    private var recentRecordingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("最近录音")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            let recent = Array(retention.allRecordings.prefix(3))
            if recent.isEmpty {
                Text("暂无已完成录音分段，工作时会自动开始记录")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ForEach(recent) { item in
                    recentRow(item)
                }
            }
        }
    }

    private func recentRow(_ item: RecordingItem) -> some View {
        let isPlayingThis = (player.currentItem?.id == item.id && player.isPlaying)
        return HStack(spacing: 8) {
            Button {
                if !item.isCurrentlyRecording {
                    player.togglePlay(item: item)
                }
            } label: {
                Image(systemName: item.isCurrentlyRecording
                      ? "record.circle.fill"
                      : (isPlayingThis ? "pause.circle.fill" : "play.circle.fill"))
                    .font(.system(size: 16))
                    .foregroundStyle(item.isCurrentlyRecording ? Color.red : Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(item.isCurrentlyRecording)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.timeRangeLabel)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    if item.isStarred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                    }
                }
                Text("\(item.dayKey) · \(item.isCurrentlyRecording ? "当前段" : item.formattedDuration) · \(item.formattedSize)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                retention.revealInFinder(item)
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("在 Finder 中显示")
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button {
                onOpenLibrary()
            } label: {
                Label("录音库", systemImage: "waveform.and.magnifyingglass")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)

            Button {
                onOpenTimeRangeExtract()
            } label: {
                Label("时段摘取", systemImage: "scissors")
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                retention.openStorageFolder()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12.5))
            }
            .buttonStyle(.plain)
            .help("打开录音文件夹")

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5))
            }
            .buttonStyle(.plain)
            .help("偏好设置")

            Divider()
                .frame(height: 12)

            Button {
                onQuit()
            } label: {
                Text("退出")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
