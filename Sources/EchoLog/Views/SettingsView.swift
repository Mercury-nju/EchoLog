import SwiftUI
import AppKit

public struct SettingsView: View {
    @ObservedObject public var coordinator: RecordingCoordinator
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var deviceManager: AudioDeviceManager
    @ObservedObject public var retention: RetentionManager
    @ObservedObject public var launchManager: LaunchAtLoginManager

    @State private var cleanupMessage: String?

    private let retentionOptions = [1, 3, 7, 14, 30]
    private let segmentOptions = [15, 30, 60, 120]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("偏好设置")
                    .font(.system(size: 22, weight: .bold))

                automationSection
                transcriptionSection
                audioSection
                retentionSection
                activityLogSection
            }
            .padding(24)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            launchManager.refreshStatus()
            deviceManager.refreshDevices()
        }
    }

    private var automationSection: some View {
        settingsCard(title: "全自动触发规则", icon: "bolt.circle.fill", accent: .blue) {
            VStack(spacing: 12) {
                settingToggleRow(
                    title: "开机自动启动 EchoLog",
                    subtitle: launchManager.statusDescription,
                    isOn: Binding(
                        get: { launchManager.isEnabled },
                        set: { launchManager.setEnabled($0) }
                    )
                )

                Divider()

                settingToggleRow(
                    title: "启用全自动录音模式",
                    subtitle: "打开电脑进入工作状态即自动开始录音，无需手动点击",
                    isOn: $settings.autoRecordEnabled
                )

                Divider()

                settingToggleRow(
                    title: "系统休眠 / 合盖时自动暂停",
                    subtitle: "合上 Mac 或进入睡眠时立刻安全保存当前段，唤醒后自动恢复",
                    isOn: $settings.pauseOnSleep
                )

                Divider()

                settingToggleRow(
                    title: "锁屏 / 息屏时自动暂停",
                    subtitle: "离开座位锁屏或屏幕自动熄灭时暂停录音，解锁瞬间恢复录音",
                    isOn: $settings.pauseOnScreenLock
                )
            }
        }
    }

    private var transcriptionSection: some View {
        settingsCard(title: "实时语音转录（本地离线）", icon: "captions.bubble.fill", accent: .indigo) {
            VStack(spacing: 14) {
                settingToggleRow(
                    title: "启用实时语音转文字",
                    subtitle: "使用 macOS 原生离线引擎将语音实时转为文字，随分段保存并支持 7 天全文检索",
                    isOn: $settings.liveTranscriptionEnabled
                )

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("识别语言")
                            .font(.system(size: 13, weight: .medium))
                        Text("切换后立即生效，无需重启录音")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $settings.transcriptionLocale) {
                        ForEach(TranscriptionLocaleOption.allCases) { opt in
                            Text(opt.displayName).tag(opt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                if coordinator.transcriber.permissionState == .denied || coordinator.transcriber.permissionState == .notDetermined {
                    Divider()
                    HStack {
                        Text("语音识别权限尚未授予，实时文字无法输出")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("打开系统设置") {
                            coordinator.openSpeechRecognitionSystemSettings()
                        }
                        .controlSize(.small)
                        Button("重新检测") {
                            coordinator.recheckSpeechPermissionAndStart()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var audioSection: some View {
        settingsCard(title: "录音分段与音质", icon: "waveform.circle.fill", accent: .red) {
            VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动分段时长")
                            .font(.system(size: 13, weight: .medium))
                        Text("连续工作时按固定时段切分文件，方便按时间轴回溯")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $settings.segmentDurationMinutes) {
                        ForEach(segmentOptions, id: \.self) { mins in
                            Text(mins >= 60 ? "每 \(mins / 60) 小时" : "每 \(mins) 分钟").tag(mins)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }

                Divider()

                settingToggleRow(
                    title: "按自然整点对齐分段",
                    subtitle: "例如 14:33 启动后于 15:00 自动切分，此后每整点一段（15:00-16:00）",
                    isOn: $settings.alignToClockBoundary
                )

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("音频编码质量 (M4A / AAC 单声道)")
                            .font(.system(size: 13, weight: .medium))
                        Text(String(
                            format: "约 %.1f MB/小时 · 按每天工作 12 小时估算，近 %d 天约占 %.2f GB",
                            settings.audioQuality.estimatedMBPerHour,
                            settings.retentionDays,
                            settings.audioQuality.estimatedMBPerHour * 12.0 * Double(settings.retentionDays) / 1024.0
                        ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $settings.audioQuality) {
                        ForEach(AudioQuality.allCases) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("输入麦克风策略")
                                .font(.system(size: 13, weight: .medium))
                            Text("推荐「优先 Mac 内置麦克风」，可避免佩戴 AirPods 听歌时被切换成低音质通话模式")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("", selection: $settings.microphonePreference) {
                            Text("优先 Mac 内置麦克风").tag(MicrophonePreference.preferBuiltIn)
                            Text("跟随系统默认输入").tag(MicrophonePreference.systemDefault)
                            Text("指定麦克风设备").tag(MicrophonePreference.specificDevice)
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }

                    if settings.microphonePreference == .specificDevice {
                        HStack {
                            Text("选择设备")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: $settings.selectedMicrophoneUID) {
                                ForEach(deviceManager.inputDevices) { dev in
                                    Text(dev.name + (dev.isBuiltIn ? " (内置)" : "")).tag(dev.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 240)
                        }
                    }
                }
            }
        }
    }

    private var retentionSection: some View {
        settingsCard(title: "循环存储与自动清理", icon: "clock.arrow.circlepath", accent: .green) {
            VStack(spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动保留天数")
                            .font(.system(size: 13, weight: .medium))
                        Text("超过此天数的历史录音会自动清理，杜绝硬盘无限膨胀")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $settings.retentionDays) {
                        ForEach(retentionOptions, id: \.self) { days in
                            Text("近 \(days) 天").tag(days)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                Divider()

                settingToggleRow(
                    title: "保护星标录音不被自动清理",
                    subtitle: "重要对话点亮星标后将永久留存，不受 \(settings.retentionDays) 天滚动清理影响",
                    isOn: $settings.protectStarredFromCleanup
                )

                Divider()

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("录音存储位置")
                            .font(.system(size: 13, weight: .medium))
                        Text(settings.storageDirectory.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Button("在 Finder 打开") {
                            retention.openStorageFolder()
                        }
                        Button("更改目录…") {
                            chooseStorageFolder()
                        }
                        if !settings.customStoragePath.isEmpty {
                            Button("恢复默认") {
                                settings.customStoragePath = ""
                            }
                        }
                    }
                    .controlSize(.small)
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前占用：\(retention.formattedTotalDiskUsage)（共 \(retention.totalRecordingCount) 段，星标 \(retention.starredCount) 段）")
                            .font(.system(size: 12.5, weight: .medium))
                        if let msg = cleanupMessage {
                            Text(msg)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.green)
                        }
                    }
                    Spacer()
                    Button("立即清理过期文件") {
                        let res = coordinator.runManualCleanup()
                        if res.deletedCount > 0 {
                            let freed = ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)
                            cleanupMessage = "已清理 \(res.deletedCount) 段过期录音，释放 \(freed)"
                        } else {
                            cleanupMessage = "没有超过 \(settings.retentionDays) 天的过期录音"
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var activityLogSection: some View {
        settingsCard(title: "自动化触发日志", icon: "list.bullet.rectangle.portrait.fill", accent: .purple) {
            if coordinator.activityLog.isEmpty {
                Text("暂无事件记录")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(coordinator.activityLog.prefix(20)) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: event.symbolName)
                                .font(.system(size: 11.5))
                                .foregroundStyle(eventColor(event.kind))
                                .frame(width: 14)

                            Text(event.formattedTime)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)

                            Text(event.message)
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)

                            Spacer()
                        }
                    }
                }
            }
        }
    }

    private func settingsCard<Content: View>(
        title: String,
        icon: String,
        accent: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(accent)
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
            }

            content()
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }

    private func settingToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private func eventColor(_ kind: ActivityEvent.Kind) -> Color {
        switch kind {
        case .started: return .red
        case .paused: return .blue
        case .segmented: return .green
        case .cleaned: return .secondary
        case .deviceChanged: return .purple
        case .warning: return .orange
        }
    }

    private func chooseStorageFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择录音目录"
        if panel.runModal() == .OK, let url = panel.url {
            settings.customStoragePath = url.path
        }
    }
}
