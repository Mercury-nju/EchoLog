import Foundation
import AVFoundation
import AppKit
import Combine

public enum RecordingState: Equatable {
    case recording
    case autoPaused(reason: String)
    case manuallyPaused
    case autoModeOff
    case permissionRequired
    case error(String)

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    public var statusTitle: String {
        switch self {
        case .recording: return "自动录音中"
        case .autoPaused(let reason): return "已自动暂停（\(reason)）"
        case .manuallyPaused: return "已手动暂停"
        case .autoModeOff: return "自动模式已关闭"
        case .permissionRequired: return "需要麦克风权限"
        case .error(let msg): return "录音异常：\(msg)"
        }
    }

    public var shortMenuLabel: String {
        switch self {
        case .recording: return "正在自动录音"
        case .autoPaused(let reason): return "自动暂停 · \(reason)"
        case .manuallyPaused: return "手动暂停"
        case .autoModeOff: return "未开启自动录音"
        case .permissionRequired: return "等待麦克风授权"
        case .error: return "录音异常"
        }
    }
}

@MainActor
public final class RecordingCoordinator: ObservableObject {
    public static let shared = RecordingCoordinator()

    public let settings: AppSettings
    public let deviceManager: AudioDeviceManager
    public let systemMonitor: SystemStateMonitor
    public let retentionManager: RetentionManager
    public let playerController: AudioPlayerController
    public let launchAtLoginManager: LaunchAtLoginManager
    public let transcriber: LiveTranscriber
    public let audioMeter = AudioMeterModel()

    private let recorderEngine = AudioRecorderEngine()

    @Published public private(set) var state: RecordingState = .autoModeOff
    @Published public private(set) var activeMicrophoneName: String = "未连接"
    @Published public private(set) var currentSegmentStartDate: Date?
    @Published public private(set) var currentSegmentElapsed: TimeInterval = 0
    @Published public private(set) var nextSegmentDate: Date?
    @Published public private(set) var isManuallyPaused: Bool = false
    @Published public private(set) var hasMicrophonePermission: Bool = false
    @Published public private(set) var activityLog: [ActivityEvent] = []

    public var onStateChanged: ((RecordingState) -> Void)?

    private var activeFileURL: URL?
    private var activeRelativeID: String?
    private var activeDeviceID: AudioDeviceID?
    private var segmentTimer: Timer?
    private var uiTickTimer: Timer?
    private var maintenanceTimer: Timer?
    private var pendingResumeWorkItem: DispatchWorkItem?
    private var consecutiveRestartCount: Int = 0
    private var cancellables = Set<AnyCancellable>()

    private init() {
        let settings = AppSettings.shared
        self.settings = settings
        self.deviceManager = AudioDeviceManager()
        self.systemMonitor = SystemStateMonitor()
        self.retentionManager = RetentionManager(storageDirectory: settings.storageDirectory)
        self.playerController = AudioPlayerController()
        self.launchAtLoginManager = LaunchAtLoginManager()
        self.transcriber = LiveTranscriber()

        wireCallbacks()
        observeSettings()
    }

    public func bootstrap() {
        logEvent(.started, "EchoLog 已启动，正在初始化全自动录音环境")
        TimeRangeExtractor.cleanupPreviewDirectory(previewExtractDirectory)
        runCleanup(silentIfEmpty: true)
        startMaintenanceTimer()

        Task {
            await retentionManager.refreshLibrary(activeFileURL: activeFileURL, activeElapsed: currentSegmentElapsed)
            await requestPermissionAndStartIfNeeded()
        }
    }

    public var previewExtractDirectory: URL {
        settings.storageDirectory.appendingPathComponent(".extracted_preview", isDirectory: true)
    }

    /// Extracts and stitches audio across any overlapping segments for [startDate, endDate].
    /// If the requested range includes the currently recording segment, seamlessly rotates and flushes it first.
    public func extractAudio(from startDate: Date, to endDate: Date) async throws -> ExtractedClipResult {
        guard endDate > startDate else {
            throw TimeRangeExtractError.invalidRange
        }

        // If endDate touches the currently active recording segment, split cleanly so the latest audio is flushed to disk
        if state.isRecording, let activeStart = currentSegmentStartDate, endDate > activeStart {
            rotateSegment(reason: "时间段摘取自动落盘")
            // Give AVAssetWriter finishWriting + TranscriptStorage save a brief moment to complete
            try? await Task.sleep(nanoseconds: 550_000_000)
        }

        await retentionManager.refreshLibrary(activeFileURL: activeFileURL, activeElapsed: currentSegmentElapsed)

        // Stop playback if playing an old preview file before replacing preview folder
        if let playingURL = playerController.currentItem?.url,
           playingURL.path.hasPrefix(previewExtractDirectory.path) {
            playerController.stop()
        }
        TimeRangeExtractor.cleanupPreviewDirectory(previewExtractDirectory)

        return try await TimeRangeExtractor.extract(
            startDate: startDate,
            endDate: endDate,
            recordings: retentionManager.allRecordings,
            outputDirectory: previewExtractDirectory
        )
    }

    public func shutdown() {
        pendingResumeWorkItem?.cancel()
        segmentTimer?.invalidate()
        uiTickTimer?.invalidate()
        maintenanceTimer?.invalidate()
        transcriber.stop(flushPending: true)
        playerController.stop()
        if recorderEngine.isRunning {
            recorderEngine.stop(synchronous: true)
        }
    }

    // MARK: - User Actions

    public func toggleManualPause() {
        if isManuallyPaused {
            isManuallyPaused = false
            logEvent(.started, "手动恢复自动录音")
            evaluateDesiredState(reason: "用户手动恢复", delay: 0)
        } else {
            isManuallyPaused = true
            stopRecording(synchronous: false)
            updateState(.manuallyPaused)
            logEvent(.paused, "用户手动暂停录音")
        }
    }

    public func splitSegmentNow() {
        guard state.isRecording else { return }
        rotateSegment(reason: "手动切分")
    }

    public func runManualCleanup() -> CleanupResult {
        let result = runCleanup(silentIfEmpty: false)
        Task {
            await retentionManager.refreshLibrary(activeFileURL: activeFileURL, activeElapsed: currentSegmentElapsed)
        }
        return result
    }

    public func refreshLibrary() {
        Task {
            await retentionManager.refreshLibrary(activeFileURL: activeFileURL, activeElapsed: currentSegmentElapsed)
        }
    }

    public func deleteRecording(_ item: RecordingItem) {
        if item.isCurrentlyRecording { return }
        if playerController.currentItem?.id == item.id {
            playerController.stop()
        }
        do {
            try retentionManager.deleteRecording(item)
            refreshLibrary()
        } catch {
            logEvent(.warning, "删除录音失败：\(error.localizedDescription)")
        }
    }

    public func toggleStar(_ item: RecordingItem) {
        retentionManager.toggleStar(for: item)
        refreshLibrary()
    }

    public func updateNote(_ item: RecordingItem, note: String) {
        retentionManager.updateNote(for: item, note: note)
        refreshLibrary()
    }

    public func openMicrophoneSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openSpeechRecognitionSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
            NSWorkspace.shared.open(url)
        }
    }

    public func recheckSpeechPermissionAndStart() {
        Task {
            let granted = await transcriber.requestAuthorizationIfNeeded()
            if granted && state.isRecording, let url = activeFileURL, let start = currentSegmentStartDate {
                transcriber.start(
                    audioURL: url,
                    segmentStartDate: start,
                    localeID: settings.transcriptionLocale.rawValue
                )
            }
        }
    }

    public func recheckPermissionAndStart() {
        Task {
            await requestPermissionAndStartIfNeeded()
        }
    }

    // MARK: - Permission & State Machine

    private func requestPermissionAndStartIfNeeded() async {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            hasMicrophonePermission = true
            evaluateDesiredState(reason: "启动就绪", delay: 0)
            requestSpeechPermissionInBackgroundIfNeeded()
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            hasMicrophonePermission = granted
            if granted {
                logEvent(.started, "已获得麦克风权限")
                evaluateDesiredState(reason: "权限已授予", delay: 0.2)
                requestSpeechPermissionInBackgroundIfNeeded()
            } else {
                updateState(.permissionRequired)
                logEvent(.warning, "麦克风权限被拒绝，请在系统设置中授权")
            }
        case .denied, .restricted:
            hasMicrophonePermission = false
            updateState(.permissionRequired)
            logEvent(.warning, "缺少麦克风权限，无法自动录音")
        @unknown default:
            hasMicrophonePermission = false
            updateState(.permissionRequired)
        }
    }

    /// Requests Speech Recognition authorization without ever blocking audio recording startup.
    private func requestSpeechPermissionInBackgroundIfNeeded() {
        guard settings.liveTranscriptionEnabled else { return }
        Task {
            let granted = await transcriber.requestAuthorizationIfNeeded()
            if granted && state.isRecording && !transcriber.isListening,
               let url = activeFileURL,
               let start = currentSegmentStartDate {
                transcriber.start(
                    audioURL: url,
                    segmentStartDate: start,
                    localeID: settings.transcriptionLocale.rawValue
                )
            }
        }
    }

    private func evaluateDesiredState(reason: String, delay: TimeInterval, synchronousStop: Bool = false) {
        pendingResumeWorkItem?.cancel()
        pendingResumeWorkItem = nil

        guard hasMicrophonePermission else {
            stopRecording(synchronous: synchronousStop)
            updateState(.permissionRequired)
            return
        }

        guard settings.autoRecordEnabled else {
            stopRecording(synchronous: synchronousStop)
            updateState(.autoModeOff)
            return
        }

        if isManuallyPaused {
            stopRecording(synchronous: synchronousStop)
            updateState(.manuallyPaused)
            return
        }

        if let pauseReason = systemMonitor.blockingPauseReason(
            pauseOnSleep: settings.pauseOnSleep,
            pauseOnScreenLock: settings.pauseOnScreenLock
        ) {
            let wasRecording = recorderEngine.isRunning
            stopRecording(synchronous: synchronousStop)
            updateState(.autoPaused(reason: pauseReason))
            if wasRecording {
                logEvent(.paused, "\(pauseReason) → 已安全保存分段并自动暂停")
            }
            return
        }

        // Desired state: recording
        if recorderEngine.isRunning {
            updateState(.recording)
            return
        }

        if delay > 0 {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.evaluateDesiredState(reason: reason, delay: 0)
                }
            }
            pendingResumeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            startRecording(triggerReason: reason)
        }
    }

    private func startRecording(triggerReason: String) {
        guard !recorderEngine.isRunning else { return }

        guard let device = deviceManager.resolvePreferredDevice(
            preference: settings.microphonePreference,
            specificUID: settings.selectedMicrophoneUID
        ) else {
            updateState(.error("未找到可用麦克风"))
            logEvent(.warning, "未检测到可用麦克风输入设备")
            return
        }

        let now = Date()
        let nextFile = retentionManager.nextOutputURL(for: now)

        do {
            try recorderEngine.start(
                outputURL: nextFile.url,
                quality: settings.audioQuality,
                deviceID: device.deviceID
            )

            activeFileURL = nextFile.url
            activeRelativeID = nextFile.relativeID
            activeDeviceID = device.deviceID
            activeMicrophoneName = device.name
            currentSegmentStartDate = now
            currentSegmentElapsed = 0

            retentionManager.recordMicrophoneMetadata(relativeID: nextFile.relativeID, microphoneName: device.name)
            updateState(.recording)
            scheduleNextSegmentTimer(from: now)
            startUITickTimer()
            if settings.liveTranscriptionEnabled {
                transcriber.start(
                    audioURL: nextFile.url,
                    segmentStartDate: now,
                    localeID: settings.transcriptionLocale.rawValue
                )
            }
            logEvent(.started, "\(triggerReason) → 自动开始录音（\(device.name)）")

            Task {
                await retentionManager.refreshLibrary(activeFileURL: activeFileURL, activeElapsed: 0)
            }
        } catch {
            updateState(.error(error.localizedDescription))
            logEvent(.warning, "启动录音失败：\(error.localizedDescription)")
        }
    }

    private func stopRecording(synchronous: Bool) {
        segmentTimer?.invalidate()
        segmentTimer = nil
        uiTickTimer?.invalidate()
        uiTickTimer = nil
        nextSegmentDate = nil

        guard recorderEngine.isRunning else {
            activeFileURL = nil
            activeRelativeID = nil
            currentSegmentStartDate = nil
            currentSegmentElapsed = 0
            audioMeter.level = 0
            return
        }

        recorderEngine.stop(synchronous: synchronous)
        transcriber.stop(flushPending: true)
        activeFileURL = nil
        activeRelativeID = nil
        currentSegmentStartDate = nil
        currentSegmentElapsed = 0
        audioMeter.level = 0

        if !synchronous {
            Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                await retentionManager.refreshLibrary(activeFileURL: nil, activeElapsed: 0)
            }
        }
    }

    private func rotateSegment(reason: String) {
        guard recorderEngine.isRunning else { return }

        let now = Date()
        let nextFile = retentionManager.nextOutputURL(for: now)

        do {
            try recorderEngine.rotateSegment(to: nextFile.url)
            activeFileURL = nextFile.url
            activeRelativeID = nextFile.relativeID
            currentSegmentStartDate = now
            currentSegmentElapsed = 0

            retentionManager.recordMicrophoneMetadata(relativeID: nextFile.relativeID, microphoneName: activeMicrophoneName)
            if settings.liveTranscriptionEnabled {
                transcriber.switchSegment(to: nextFile.url, newSegmentStartDate: now)
            }
            scheduleNextSegmentTimer(from: now)
            logEvent(.segmented, "\(reason) → 自动归档上一段并无缝开启新分段")

            _ = runCleanup(silentIfEmpty: true)
            Task {
                try? await Task.sleep(nanoseconds: 400_000_000)
                await retentionManager.refreshLibrary(activeFileURL: activeFileURL, activeElapsed: currentSegmentElapsed)
            }
        } catch {
            logEvent(.warning, "分段切换失败，正在重启录音引擎：\(error.localizedDescription)")
            stopRecording(synchronous: true)
            evaluateDesiredState(reason: "分段恢复", delay: 0.8)
        }
    }

    // MARK: - Wiring & Observers

    private func wireCallbacks() {
        systemMonitor.onLifecycleEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .systemWillSleep:
                // Synchronously finalize so macOS sleep never corrupts the file
                self.evaluateDesiredState(reason: event.rawValue, delay: 0, synchronousStop: true)
            case .screenLocked, .screenDidSleep, .sessionResigned:
                self.evaluateDesiredState(reason: event.rawValue, delay: 0, synchronousStop: false)
            case .systemDidWake:
                // Wait briefly for CoreAudio hardware to settle after waking
                self.evaluateDesiredState(reason: event.rawValue, delay: 1.5)
            case .screenUnlocked, .screenDidWake, .sessionBecameActive:
                self.evaluateDesiredState(reason: event.rawValue, delay: 0.8)
            }
        }

        deviceManager.onDevicesChanged = { [weak self] in
            guard let self else { return }
            guard self.state.isRecording else { return }

            let resolved = self.deviceManager.resolvePreferredDevice(
                preference: self.settings.microphonePreference,
                specificUID: self.settings.selectedMicrophoneUID
            )
            if resolved?.deviceID != self.activeDeviceID {
                let targetName = resolved?.name ?? "默认设备"
                self.logEvent(.deviceChanged, "音频设备变动 → 自动切换至「\(targetName)」")
                self.stopRecording(synchronous: true)
                self.evaluateDesiredState(reason: "切换麦克风", delay: 0.6)
            }
        }

        recorderEngine.onAudioLevel = { [weak self] level in
            self?.audioMeter.level = level
        }

        recorderEngine.onPCMBuffer = { [weak self] buffer, level in
            guard let self else { return }
            self.transcriber.appendAudioBuffer(buffer, normalizedLevel: level)
        }

        recorderEngine.onConfigurationChanged = { [weak self] in
            guard let self else { return }
            guard self.state.isRecording else { return }
            let backoff = self.nextRestartBackoffDelay()
            self.logEvent(.deviceChanged, "检测到音频硬件配置变更，\(String(format: "%.1f", backoff)) 秒后自动重连麦克风")
            self.stopRecording(synchronous: true)
            self.evaluateDesiredState(reason: "音频配置变更恢复", delay: backoff)
        }

        recorderEngine.onSegmentFinalized = { [weak self] _, _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.retentionManager.refreshLibrary(
                    activeFileURL: self.activeFileURL,
                    activeElapsed: self.currentSegmentElapsed
                )
            }
        }

        recorderEngine.onError = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let backoff = self.nextRestartBackoffDelay()
                self.logEvent(.warning, "写入音频异常：\(error.localizedDescription)，\(String(format: "%.1f", backoff)) 秒后自动恢复")
                self.stopRecording(synchronous: true)
                self.evaluateDesiredState(reason: "异常自动恢复", delay: backoff)
            }
        }
    }

    private func observeSettings() {
        settings.$autoRecordEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled {
                    self.isManuallyPaused = false
                    self.logEvent(.started, "已开启全自动录音模式")
                } else {
                    self.logEvent(.paused, "已关闭全自动录音模式")
                }
                self.evaluateDesiredState(reason: "自动模式切换", delay: 0)
            }
            .store(in: &cancellables)

        settings.$pauseOnScreenLock
            .dropFirst()
            .sink { [weak self] _ in
                self?.evaluateDesiredState(reason: "锁屏策略变更", delay: 0)
            }
            .store(in: &cancellables)

        settings.$pauseOnSleep
            .dropFirst()
            .sink { [weak self] _ in
                self?.evaluateDesiredState(reason: "休眠策略变更", delay: 0)
            }
            .store(in: &cancellables)

        settings.$segmentDurationMinutes
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.state.isRecording, let start = self.currentSegmentStartDate else { return }
                self.scheduleNextSegmentTimer(from: start)
            }
            .store(in: &cancellables)

        settings.$alignToClockBoundary
            .dropFirst()
            .sink { [weak self] _ in
                guard let self, self.state.isRecording, let start = self.currentSegmentStartDate else { return }
                self.scheduleNextSegmentTimer(from: start)
            }
            .store(in: &cancellables)

        Publishers.Merge3(
            settings.$audioQuality.dropFirst().map { _ in () },
            settings.$microphonePreference.dropFirst().map { _ in () },
            settings.$selectedMicrophoneUID.dropFirst().map { _ in () }
        )
        .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            guard let self, self.state.isRecording else { return }
            self.logEvent(.deviceChanged, "录音参数或麦克风变更 → 重新应用配置")
            self.stopRecording(synchronous: true)
            self.evaluateDesiredState(reason: "应用新设置", delay: 0.3)
        }
        .store(in: &cancellables)

        settings.$retentionDays
            .dropFirst()
            .sink { [weak self] days in
                guard let self else { return }
                _ = self.runCleanup(silentIfEmpty: true)
                self.logEvent(.cleaned, "自动清理策略已调整为保留近 \(days) 天")
                self.refreshLibrary()
            }
            .store(in: &cancellables)

        settings.$customStoragePath
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                let wasRecording = self.state.isRecording
                if wasRecording {
                    self.stopRecording(synchronous: true)
                }
                self.retentionManager.updateStorageDirectory(self.settings.storageDirectory)
                self.refreshLibrary()
                if wasRecording {
                    self.evaluateDesiredState(reason: "存储目录变更", delay: 0.3)
                }
            }
            .store(in: &cancellables)

        settings.$liveTranscriptionEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled {
                    Task {
                        let granted = await self.transcriber.requestAuthorizationIfNeeded()
                        if granted && self.state.isRecording,
                           let url = self.activeFileURL,
                           let start = self.currentSegmentStartDate {
                            self.transcriber.start(
                                audioURL: url,
                                segmentStartDate: start,
                                localeID: self.settings.transcriptionLocale.rawValue
                            )
                        }
                    }
                } else {
                    self.transcriber.stop(flushPending: true)
                }
            }
            .store(in: &cancellables)

        settings.$transcriptionLocale
            .dropFirst()
            .sink { [weak self] locale in
                self?.transcriber.updateLocale(locale.rawValue)
            }
            .store(in: &cancellables)
    }

    // MARK: - Timers & Cleanup

    private func scheduleNextSegmentTimer(from startDate: Date) {
        segmentTimer?.invalidate()
        let minutes = max(5, settings.segmentDurationMinutes)
        let targetDate = computeNextBoundary(from: Date(), segmentMinutes: minutes, alignToClock: settings.alignToClockBoundary, segmentStart: startDate)
        nextSegmentDate = targetDate

        let interval = max(5.0, targetDate.timeIntervalSinceNow)
        segmentTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rotateSegment(reason: "到达时段边界")
            }
        }
        segmentTimer?.tolerance = 1.0
    }

    private func computeNextBoundary(from now: Date, segmentMinutes: Int, alignToClock: Bool, segmentStart: Date) -> Date {
        if !alignToClock {
            return segmentStart.addingTimeInterval(TimeInterval(segmentMinutes * 60))
        }

        let calendar = Calendar.current
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let totalMinutesToday = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let nextBucketMinutes = ((totalMinutesToday / segmentMinutes) + 1) * segmentMinutes

        guard let startOfDay = calendar.startOfDay(for: now) as Date? else {
            return now.addingTimeInterval(TimeInterval(segmentMinutes * 60))
        }
        return startOfDay.addingTimeInterval(TimeInterval(nextBucketMinutes * 60))
    }

    private func startUITickTimer() {
        uiTickTimer?.invalidate()
        uiTickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.currentSegmentStartDate, self.state.isRecording else { return }
                let elapsed = max(0, Date().timeIntervalSince(start))
                self.currentSegmentElapsed = elapsed
                if elapsed >= 10.0 && self.consecutiveRestartCount > 0 {
                    self.consecutiveRestartCount = 0
                }
            }
        }
    }

    private func nextRestartBackoffDelay() -> TimeInterval {
        consecutiveRestartCount += 1
        let delay = min(25.0, 1.5 * pow(2.0, Double(consecutiveRestartCount - 1)))
        return delay
    }

    private func startMaintenanceTimer() {
        maintenanceTimer?.invalidate()
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 3600.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = self.runCleanup(silentIfEmpty: true)
                await self.retentionManager.refreshLibrary(
                    activeFileURL: self.activeFileURL,
                    activeElapsed: self.currentSegmentElapsed
                )
            }
        }
    }

    @discardableResult
    private func runCleanup(silentIfEmpty: Bool) -> CleanupResult {
        let result = retentionManager.performCleanup(
            retentionDays: settings.retentionDays,
            protectStarred: settings.protectStarredFromCleanup,
            activeFileURL: activeFileURL
        )
        if result.deletedCount > 0 {
            let freed = ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file)
            logEvent(.cleaned, "自动清理了 \(result.deletedCount) 段超过 \(settings.retentionDays) 天的录音，释放 \(freed)")
        } else if !silentIfEmpty {
            logEvent(.cleaned, "检查完成，暂无超过 \(settings.retentionDays) 天的过期录音")
        }
        return result
    }

    private func updateState(_ newState: RecordingState) {
        guard state != newState else { return }
        state = newState
        onStateChanged?(newState)
    }

    private func logEvent(_ kind: ActivityEvent.Kind, _ message: String) {
        let event = ActivityEvent(kind: kind, message: message)
        activityLog.insert(event, at: 0)
        if activityLog.count > 120 {
            activityLog.removeLast(activityLog.count - 120)
        }
    }
}
