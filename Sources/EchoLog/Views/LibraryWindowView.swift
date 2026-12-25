import SwiftUI

public enum SidebarDestination: Hashable {
    case liveTranscript
    case timeRangeExtract
    case allRecordings
    case starred
    case day(String)   // YYYY-MM-DD
    case settings
}

public struct LibraryWindowView: View {
    @ObservedObject public var coordinator: RecordingCoordinator
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var retention: RetentionManager
    @ObservedObject public var player: AudioPlayerController
    @ObservedObject public var transcriber: LiveTranscriber

    @Binding public var selection: SidebarDestination?
    public let onToggleFloatingCaption: () -> Void
    @State private var searchText: String = ""
    @State private var editingNoteItem: RecordingItem?
    @State private var draftNote: String = ""
    @State private var expandedTranscriptIDs: Set<String> = []
    @State private var cachedTranscripts: [String: [TranscriptEntry]] = [:]

    public var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 215, ideal: 240, max: 280)
        } detail: {
            VStack(spacing: 0) {
                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                PlayerBarView(
                    player: player,
                    onRevealInFinder: { retention.revealInFinder($0) }
                )
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .sheet(item: $editingNoteItem) { item in
            noteEditorSheet(for: item)
        }
        .onAppear {
            coordinator.refreshLibrary()
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            liveMiniStatusCard
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

            List(selection: $selection) {
                Section("实时") {
                    sidebarRow(
                        title: "实时转录",
                        icon: "captions.bubble.fill",
                        badge: coordinator.state.isRecording && settings.liveTranscriptionEnabled ? "LIVE" : "",
                        tint: .red
                    )
                    .tag(SidebarDestination.liveTranscript)

                    sidebarRow(
                        title: "时间段摘取",
                        icon: "scissors",
                        badge: "",
                        tint: .accentColor
                    )
                    .tag(SidebarDestination.timeRangeExtract)
                }

                Section("录音库") {
                    sidebarRow(
                        title: "全部录音",
                        icon: "waveform",
                        badge: "\(retention.totalRecordingCount)",
                        tint: .accentColor
                    )
                    .tag(SidebarDestination.allRecordings)

                    sidebarRow(
                        title: "星标收藏",
                        icon: "star.fill",
                        badge: "\(retention.starredCount)",
                        tint: .yellow
                    )
                    .tag(SidebarDestination.starred)
                }

                if !retention.dayGroups.isEmpty {
                    Section("按日期（近 \(settings.retentionDays) 天）") {
                        ForEach(retention.dayGroups) { group in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(group.displayTitle)
                                        .font(.system(size: 13, weight: .medium))
                                    Text(group.formattedTotalDuration)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(group.items.count)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                            }
                            .padding(.vertical, 2)
                            .tag(SidebarDestination.day(group.id))
                        }
                    }
                }

                Section("系统") {
                    Label("偏好设置与日志", systemImage: "gearshape")
                        .tag(SidebarDestination.settings)
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("已用 \(retention.formattedTotalDiskUsage)")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("保留近 \(settings.retentionDays) 天 · 自动滚动清理")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    retention.openStorageFolder()
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .help("在 Finder 中打开存储目录")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private var liveMiniStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(coordinator.state.isRecording ? Color.red : Color.secondary)
                    .frame(width: 8, height: 8)

                Text(coordinator.state.shortMenuLabel)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)

                Spacer()

                if coordinator.state.isRecording {
                    Text(formatElapsed(coordinator.currentSegmentElapsed))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.red)
                }
            }

            if coordinator.state.isRecording {
                LevelMeterView(
                    meter: coordinator.audioMeter,
                    isRecording: true,
                    barCount: 20
                )
            } else if case .permissionRequired = coordinator.state {
                Button("授予定时麦克风权限") {
                    coordinator.openMicrophoneSystemSettings()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func sidebarRow(title: String, icon: String, badge: String, tint: Color) -> some View {
        HStack {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(tint)
            }
            Spacer()
            Text(badge)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Detail Content

    @ViewBuilder
    private var detailContent: some View {
        switch selection ?? .liveTranscript {
        case .liveTranscript:
            LiveTranscriptView(
                coordinator: coordinator,
                settings: settings,
                transcriber: transcriber,
                onToggleFloatingCaption: onToggleFloatingCaption
            )
        case .timeRangeExtract:
            TimeRangeExtractView(
                coordinator: coordinator,
                retention: retention,
                player: player,
                transcriber: transcriber
            )
        case .settings:
            SettingsView(
                coordinator: coordinator,
                settings: settings,
                deviceManager: coordinator.deviceManager,
                retention: retention,
                launchManager: coordinator.launchAtLoginManager
            )
        case .allRecordings:
            recordingsListView(
                title: "全部录音",
                subtitle: "自动按每 \(settings.segmentDurationMinutes) 分钟连续分段保存",
                groups: filteredDayGroups(from: retention.dayGroups)
            )
        case .starred:
            let starredGroups = retention.dayGroups.compactMap { group -> RecordingDayGroup? in
                let filtered = group.items.filter(\.isStarred)
                guard !filtered.isEmpty else { return nil }
                return RecordingDayGroup(id: group.id, date: group.date, items: filtered)
            }
            recordingsListView(
                title: "星标收藏",
                subtitle: settings.protectStarredFromCleanup ? "已开启自动清理豁免，星标分段将永久保留" : "星标分段可在设置中开启自动清理豁免",
                groups: filteredDayGroups(from: starredGroups)
            )
        case .day(let dayKey):
            if let group = retention.dayGroups.first(where: { $0.id == dayKey }) {
                recordingsListView(
                    title: "\(group.displayTitle)（\(group.subtitle)）",
                    subtitle: "共 \(group.items.count) 段 · 累计 \(group.formattedTotalDuration) · \(ByteCountFormatter.string(fromByteCount: group.totalSize, countStyle: .file))",
                    groups: filteredDayGroups(from: [group])
                )
            } else {
                emptyStateView(
                    icon: "calendar.badge.clock",
                    title: "该日期暂无录音",
                    message: "可能已被自动清理或手动删除"
                )
            }
        }
    }

    private func recordingsListView(
        title: String,
        subtitle: String,
        groups: [RecordingDayGroup]
    ) -> some View {
        VStack(spacing: 0) {
            // Top Toolbar Header
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 19, weight: .bold))
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                    TextField("搜索时间、备注或转写文字…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .frame(width: 220)

                Button {
                    coordinator.refreshLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("刷新录音列表")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            if groups.isEmpty {
                emptyStateView(
                    icon: "waveform.circle",
                    title: searchText.isEmpty ? "暂无录音记录" : "没有匹配的录音",
                    message: searchText.isEmpty
                        ? "只要打开电脑工作，EchoLog 会自动在后台持续按时段录音"
                        : "换个关键词试试看"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(group.displayTitle)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text(group.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(group.items.count) 段 · \(group.formattedTotalDuration)")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 4)

                                VStack(spacing: 6) {
                                    ForEach(group.items) { item in
                                        recordingRow(item)
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private func recordingRow(_ item: RecordingItem) -> some View {
        let isSelectedForPlay = (player.currentItem?.id == item.id)
        let isPlayingThis = isSelectedForPlay && player.isPlaying
        let isExpanded = expandedTranscriptIDs.contains(item.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                // Play / Live Indicator Button
                Button {
                    if !item.isCurrentlyRecording {
                        player.togglePlay(item: item)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(item.isCurrentlyRecording
                                  ? Color.red.opacity(0.14)
                                  : (isSelectedForPlay ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06)))
                            .frame(width: 34, height: 34)

                        Image(systemName: item.isCurrentlyRecording
                              ? "waveform"
                              : (isPlayingThis ? "pause.fill" : "play.fill"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(item.isCurrentlyRecording ? Color.red : (isSelectedForPlay ? Color.accentColor : Color.primary))
                    }
                }
                .buttonStyle(.plain)
                .disabled(item.isCurrentlyRecording)

                // Main Info
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(item.timeRangeLabel)
                            .font(.system(size: 13.5, weight: .semibold, design: .monospaced))

                        if item.isCurrentlyRecording {
                            Text("录制中")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.red, in: Capsule())
                        }

                        if !item.note.isEmpty {
                            Text(item.note)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 10) {
                        Label(item.isCurrentlyRecording ? formatElapsed(coordinator.currentSegmentElapsed) : item.formattedDuration, systemImage: "timer")
                        Label(item.formattedSize, systemImage: "doc")
                        if item.transcriptCount > 0 {
                            Label("\(item.transcriptCount) 条文字", systemImage: "text.alignleft")
                        }
                        if !item.microphoneName.isEmpty {
                            Label(item.microphoneName, systemImage: "mic")
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    if !item.transcriptText.isEmpty && !isExpanded {
                        Text(item.transcriptText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.top, 1)
                    }
                }

                Spacer()

                // Row Actions
                HStack(spacing: 6) {
                    if item.transcriptCount > 0 {
                        Button {
                            if isExpanded {
                                expandedTranscriptIDs.remove(item.id)
                            } else {
                                if cachedTranscripts[item.id] == nil {
                                    cachedTranscripts[item.id] = TranscriptStorage.load(for: item.url)
                                }
                                expandedTranscriptIDs.insert(item.id)
                            }
                        } label: {
                            Image(systemName: isExpanded ? "text.bubble.fill" : "text.bubble")
                                .font(.system(size: 13))
                                .foregroundStyle(isExpanded ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(isExpanded ? "收起转写文字" : "展开转写文字（点击句子可跳转播放）")
                    }

                    Button {
                        coordinator.toggleStar(item)
                    } label: {
                        Image(systemName: item.isStarred ? "star.fill" : "star")
                            .font(.system(size: 13))
                            .foregroundStyle(item.isStarred ? Color.yellow : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(item.isStarred ? "取消星标" : "星标保护（免于自动清理）")

                    Button {
                        draftNote = item.note
                        editingNoteItem = item
                    } label: {
                        Image(systemName: item.note.isEmpty ? "square.and.pencil" : "note.text")
                            .font(.system(size: 13))
                            .foregroundStyle(item.note.isEmpty ? Color.secondary : Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .help("添加/编辑备注")

                    Button {
                        retention.revealInFinder(item)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("在 Finder 中显示")

                    if !item.isCurrentlyRecording {
                        Button {
                            coordinator.deleteRecording(item)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("删除此分段")
                    }
                }
            }

            if isExpanded {
                let entries = cachedTranscripts[item.id] ?? []
                if !entries.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(entries) { entry in
                            Button {
                                if !item.isCurrentlyRecording {
                                    player.play(item: item, at: entry.offsetSeconds)
                                }
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(entry.formattedTime)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 56, alignment: .leading)
                                    Text(entry.text)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.vertical, 3)
                                .padding(.horizontal, 6)
                                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelectedForPlay ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isSelectedForPlay ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func noteEditorSheet(for item: RecordingItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("备注标签")
                .font(.system(size: 15, weight: .semibold))
            Text("\(item.dayKey) · \(item.timeRangeLabel)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)

            TextField("例如：产品评审会 / 与张总讨论方案…", text: $draftNote)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") {
                    editingNoteItem = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("保存") {
                    coordinator.updateNote(item, note: draftNote.trimmingCharacters(in: .whitespacesAndNewlines))
                    editingNoteItem = nil
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func emptyStateView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 38))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func filteredDayGroups(from groups: [RecordingDayGroup]) -> [RecordingDayGroup] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return groups }

        return groups.compactMap { group in
            let matches = group.items.filter { item in
                item.timeRangeLabel.lowercased().contains(q) ||
                item.dayKey.lowercased().contains(q) ||
                item.note.lowercased().contains(q) ||
                item.microphoneName.lowercased().contains(q) ||
                item.transcriptText.lowercased().contains(q)
            }
            guard !matches.isEmpty else { return nil }
            return RecordingDayGroup(id: group.id, date: group.date, items: matches)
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
