import Foundation
@preconcurrency import Speech
@preconcurrency import AVFoundation
import Combine

public enum SpeechPermissionState: Equatable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

/// Thread-safe audio bridge for macOS 26 SpeechAnalyzer (AsyncStream<AnalyzerInput>)
/// Converts incoming mono Float32 PCM to SpeechAnalyzer's preferred 16kHz Int16 format
/// with gentle adaptive gain boost for desk-distance Mac microphones.
@available(macOS 26.0, *)
private final class SpeechAnalyzerFeedBox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.echolog.speechanalyzer.feed", qos: .userInitiated)
    private let lock = NSLock()
    private var _isAccepting = false

    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var lastSourceFormat: AVAudioFormat?
    private var smoothedGain: Float = 2.0

    var isAccepting: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isAccepting
        }
        set {
            lock.lock()
            _isAccepting = newValue
            lock.unlock()
        }
    }

    func start(continuation: AsyncStream<AnalyzerInput>.Continuation, targetFormat: AVAudioFormat) {
        queue.sync {
            self.continuation = continuation
            self.targetFormat = targetFormat
            self.converter = nil
            self.lastSourceFormat = nil
            self.smoothedGain = 2.0
        }
        isAccepting = true
    }

    func stop() {
        isAccepting = false
        queue.sync {
            self.continuation?.finish()
            self.continuation = nil
            self.converter = nil
            self.targetFormat = nil
            self.lastSourceFormat = nil
        }
    }

    func feed(rawBuffer: AVAudioPCMBuffer) {
        guard isAccepting else { return }
        guard let copy = copyFloat32MonoBuffer(rawBuffer) else { return }

        queue.async { [weak self] in
            guard let self,
                  let continuation = self.continuation,
                  let targetFormat = self.targetFormat else {
                return
            }

            // Gentle adaptive gain boost for desk-distance voices:
            // - Quiet speech (~-38dB RMS) gets lifted ~2.5x–3.2x into sweet spot for ASR
            // - Loud close-mic speech stays near 1.0x with soft tanh limiter (zero clipping)
            // - Very quiet room noise floor (<-52dB) is left unboosted so noise isn't pumped
            self.applyAdaptiveVoiceBoost(copy)

            if self.converter == nil || self.lastSourceFormat != copy.format {
                self.converter = AVAudioConverter(from: copy.format, to: targetFormat)
                self.lastSourceFormat = copy.format
            }

            guard let converter = self.converter else { return }
            let ratio = targetFormat.sampleRate / copy.format.sampleRate
            let outCapacity = AVAudioFrameCount(ceil(Double(copy.frameLength) * ratio)) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                return
            }

            var err: NSError?
            var supplied = false
            let status = converter.convert(to: outBuffer, error: &err) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return copy
            }

            if status != .error, err == nil, outBuffer.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: outBuffer))
            }
        }
    }

    private func applyAdaptiveVoiceBoost(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }

        var sumSq: Float = 0
        for i in 0..<count {
            let v = samples[i]
            sumSq += v * v
        }
        let rms = sqrt(sumSq / Float(count))

        // Target RMS ~0.08 (-22 dBFS), max gain 3.5x, min gain 1.0x
        let desiredGain: Float
        if rms < 0.0025 {
            // Pure ambient silence floor (<-52 dB): don't pump background hiss
            desiredGain = 1.0
        } else {
            desiredGain = min(3.5, max(1.0, 0.08 / rms))
        }

        // Smooth gain envelope to prevent abrupt volume jumps
        let alpha: Float = desiredGain < smoothedGain ? 0.35 : 0.12
        smoothedGain = smoothedGain * (1 - alpha) + desiredGain * alpha

        if smoothedGain > 1.02 {
            let g = smoothedGain
            for i in 0..<count {
                samples[i] = tanh(samples[i] * g)
            }
        }
    }

    private func copyFloat32MonoBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        if let src = buffer.floatChannelData?[0], let dst = copy.floatChannelData?[0] {
            memcpy(dst, src, Int(buffer.frameLength) * MemoryLayout<Float>.size)
            return copy
        }
        return nil
    }
}

/// Legacy fallback audio feed box for macOS 14–15 (SFSpeechRecognizer).
private final class LegacySpeechFeedBox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.echolog.legacyspeech.feed", qos: .utility)
    private let lock = NSLock()
    private var _isAccepting = false
    private var request: SFSpeechAudioBufferRecognitionRequest?

    var isAccepting: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _isAccepting }
        set { lock.lock(); _isAccepting = newValue; lock.unlock() }
    }

    func activate(request: SFSpeechAudioBufferRecognitionRequest) {
        queue.sync { self.request = request }
        isAccepting = true
    }

    func deactivate() -> SFSpeechAudioBufferRecognitionRequest? {
        isAccepting = false
        return queue.sync {
            let old = self.request
            self.request = nil
            return old
        }
    }

    func feed(rawBuffer: AVAudioPCMBuffer) {
        guard isAccepting else { return }
        guard let copy = AVAudioPCMBuffer(pcmFormat: rawBuffer.format, frameCapacity: rawBuffer.frameLength) else { return }
        copy.frameLength = rawBuffer.frameLength
        if let src = rawBuffer.floatChannelData?[0], let dst = copy.floatChannelData?[0] {
            let count = Int(rawBuffer.frameLength)
            for i in 0..<count {
                dst[i] = tanh(src[i] * 2.5)
            }
        }
        queue.async { [weak self] in
            self?.request?.append(copy)
        }
    }
}

/// 24/7 continuous on-device live speech transcriber.
/// Uses Apple's next-gen macOS 26 SpeechAnalyzer + SpeechTranscriber (zero 60s limit, instant volatile streaming,
/// Neural Engine accuracy) with automatic fallback to SFSpeechRecognizer on older macOS or uninstalled locales.
@MainActor
public final class LiveTranscriber: ObservableObject {
    @Published public private(set) var permissionState: SpeechPermissionState = .notDetermined
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var isWaitingForVoice: Bool = false
    @Published public private(set) var livePartialText: String = ""
    @Published public private(set) var currentEntries: [TranscriptEntry] = []
    @Published public private(set) var statusNote: String = ""

    public var onEntriesUpdated: ((URL, [TranscriptEntry]) -> Void)?

    // Modern macOS 26 engine (stored as Any? to preserve macOS 14 deployment target compatibility)
    private var modernFeedBox: Any?
    private var modernSessionTask: Task<Void, Never>?

    // Legacy macOS 14-15 fallback engine
    private let legacyFeedBox = LegacySpeechFeedBox()
    private var legacyRecognizer: SFSpeechRecognizer?
    private var legacyTask: SFSpeechRecognitionTask?
    private var legacyRollTimer: Timer?
    private var legacyRestartWorkItem: DispatchWorkItem?
    private var legacySessionToken = UUID()

    private var currentLocaleID: String = "zh-CN"
    private var activeAudioURL: URL?
    private var activeSegmentStartDate: Date?
    private var currentUtteranceStartDate: Date?
    private var isEnabledAndRunning: Bool = false
    private var activeRunID = UUID()

    public init() {
        if #available(macOS 26.0, *) {
            self.modernFeedBox = SpeechAnalyzerFeedBox()
        }
        syncPermissionState()
    }

    public func syncPermissionState() {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            permissionState = .authorized
        case .notDetermined:
            permissionState = .notDetermined
        case .denied, .restricted:
            permissionState = .denied
        @unknown default:
            permissionState = .unavailable
        }
    }

    public func requestAuthorizationIfNeeded() async -> Bool {
        syncPermissionState()
        if permissionState == .authorized { return true }
        if permissionState == .denied { return false }

        let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { authStatus in
                continuation.resume(returning: authStatus)
            }
        }
        syncPermissionState()
        return status == .authorized
    }

    public func start(audioURL: URL, segmentStartDate: Date, localeID: String) {
        stop(flushPending: true)

        syncPermissionState()
        guard permissionState == .authorized else {
            statusNote = "等待语音识别权限"
            return
        }

        self.currentLocaleID = localeID
        self.activeAudioURL = audioURL
        self.activeSegmentStartDate = segmentStartDate
        self.currentEntries = TranscriptStorage.load(for: audioURL)
        self.livePartialText = ""
        self.currentUtteranceStartDate = nil
        self.isEnabledAndRunning = true
        self.isListening = true
        self.isWaitingForVoice = false

        let runID = UUID()
        self.activeRunID = runID

        if #available(macOS 26.0, *) {
            startModernSpeechAnalyzer(localeID: localeID, runID: runID)
        } else {
            startLegacyRecognizer(localeID: localeID)
        }
    }

    public func switchSegment(to newAudioURL: URL, newSegmentStartDate: Date) {
        guard isEnabledAndRunning else { return }

        // Commit any in-flight volatile text to the previous segment before switching
        commitTextIfNeeded(livePartialText)
        livePartialText = ""
        currentUtteranceStartDate = nil

        self.activeAudioURL = newAudioURL
        self.activeSegmentStartDate = newSegmentStartDate
        self.currentEntries = []
        // Note: SpeechAnalyzer has NO duration limit, so it stays continuously running across hour boundaries!
    }

    public func updateLocale(_ localeID: String) {
        guard localeID != currentLocaleID else { return }
        currentLocaleID = localeID
        guard isEnabledAndRunning, let url = activeAudioURL, let segStart = activeSegmentStartDate else { return }
        self.start(audioURL: url, segmentStartDate: segStart, localeID: localeID)
    }

    public func stop(flushPending: Bool = true) {
        isEnabledAndRunning = false
        activeRunID = UUID()

        if flushPending {
            commitTextIfNeeded(livePartialText)
        }
        livePartialText = ""
        currentUtteranceStartDate = nil

        if #available(macOS 26.0, *) {
            (modernFeedBox as? SpeechAnalyzerFeedBox)?.stop()
            modernSessionTask?.cancel()
            modernSessionTask = nil
        }

        tearDownLegacySession()
        isListening = false
        isWaitingForVoice = false
        statusNote = ""
    }

    /// Thread-safe audio feed called from AudioRecorderEngine's audio tap.
    nonisolated public func appendAudioBuffer(_ buffer: AVAudioPCMBuffer, normalizedLevel: Float) {
        if #available(macOS 26.0, *) {
            // Fast path: SpeechAnalyzerFeedBox checks its atomic lock before allocating anything
            if let box = _unsafeModernBoxForAudioTap {
                box.feed(rawBuffer: buffer)
                return
            }
        }
        legacyFeedBox.feed(rawBuffer: buffer)
    }

    // Nonisolated constant reference cached safely for audio thread access
    private nonisolated(unsafe) var _cachedModernBox: AnyObject?
    @available(macOS 26.0, *)
    private nonisolated var _unsafeModernBoxForAudioTap: SpeechAnalyzerFeedBox? {
        _cachedModernBox as? SpeechAnalyzerFeedBox
    }

    // MARK: - macOS 26 SpeechAnalyzer + SpeechTranscriber (Primary Engine)

    @available(macOS 26.0, *)
    private func startModernSpeechAnalyzer(localeID: String, runID: UUID) {
        guard let box = modernFeedBox as? SpeechAnalyzerFeedBox else {
            startLegacyRecognizer(localeID: localeID)
            return
        }
        _cachedModernBox = box

        modernSessionTask?.cancel()
        modernSessionTask = Task { [weak self] in
            guard let self else { return }
            let requestedLocale = Locale(identifier: localeID)

            // Resolve best matching SpeechTranscriber locale
            let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale)
            let installedLocales = await SpeechTranscriber.installedLocales
            let isInstalled = supportedLocale.map { target in
                installedLocales.contains { $0.identifier(.bcp47).caseInsensitiveCompare(target.identifier(.bcp47)) == .orderedSame }
            } ?? false

            guard !Task.isCancelled, self.activeRunID == runID, self.isEnabledAndRunning else { return }

            if let targetLocale = supportedLocale, isInstalled {
                await self.runSpeechTranscriberLoop(locale: targetLocale, box: box, runID: runID)
            } else if let targetLocale = supportedLocale {
                // Model supported on macOS 26 but not yet downloaded: download in background and start DictationTranscriber or Legacy immediately
                self.statusNote = "正在下载高精度本地语音模型…"
                let tempTranscriber = SpeechTranscriber(locale: targetLocale, preset: .progressiveTranscription)
                if let installRequest = try? await AssetInventory.assetInstallationRequest(supporting: [tempTranscriber]) {
                    Task.detached(priority: .utility) {
                        try? await installRequest.downloadAndInstall()
                        await MainActor.run { [weak self] in
                            guard let self, self.isEnabledAndRunning, self.currentLocaleID == localeID,
                                  let url = self.activeAudioURL, let segStart = self.activeSegmentStartDate else { return }
                            self.start(audioURL: url, segmentStartDate: segStart, localeID: localeID)
                        }
                    }
                }
                // Fall back to DictationTranscriber if installed for this locale, else Legacy SFSpeechRecognizer
                let dictInstalled = await DictationTranscriber.installedLocales
                if let dictLocale = await DictationTranscriber.supportedLocale(equivalentTo: requestedLocale),
                   dictInstalled.contains(where: { $0.identifier(.bcp47).caseInsensitiveCompare(dictLocale.identifier(.bcp47)) == .orderedSame }) {
                    await self.runDictationTranscriberLoop(locale: dictLocale, box: box, runID: runID)
                } else {
                    self._cachedModernBox = nil
                    self.startLegacyRecognizer(localeID: localeID)
                }
            } else {
                self._cachedModernBox = nil
                self.startLegacyRecognizer(localeID: localeID)
            }
        }
    }

    @available(macOS 26.0, *)
    private func runSpeechTranscriberLoop(locale: Locale, box: SpeechAnalyzerFeedBox, runID: UUID) async {
        // Reserve locale in macOS 26 AssetInventory so SpeechAnalyzer has formal allocation
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier(.bcp47).caseInsensitiveCompare(locale.identifier(.bcp47)) == .orderedSame }) {
            _ = try? await AssetInventory.reserve(locale: locale)
        }

        while !Task.isCancelled && activeRunID == runID && isEnabledAndRunning {
            do {
                let transcriber = SpeechTranscriber(
                    locale: locale,
                    transcriptionOptions: [],
                    reportingOptions: [.volatileResults, .fastResults],
                    attributeOptions: []
                )
                let analyzer = SpeechAnalyzer(modules: [transcriber])

                guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    throw NSError(domain: "EchoLog", code: -1, userInfo: [NSLocalizedDescriptionKey: "无可用音频格式"])
                }

                let (inputStream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
                box.start(continuation: continuation, targetFormat: bestFormat)

                self.statusNote = "神经引擎实时转录中"
                self.isWaitingForVoice = false

                let resultsTask = Task { @MainActor [weak self] in
                    do {
                        for try await result in transcriber.results {
                            guard let self, self.activeRunID == runID, self.isEnabledAndRunning else { break }
                            let cleaned = Self.cleanTranscriptText(String(result.text.characters))
                            guard !cleaned.isEmpty else { continue }

                            if result.isFinal {
                                self.commitTextIfNeeded(cleaned)
                                self.livePartialText = ""
                                self.currentUtteranceStartDate = nil
                            } else {
                                if self.currentUtteranceStartDate == nil {
                                    self.currentUtteranceStartDate = Date()
                                }
                                self.livePartialText = cleaned
                            }
                        }
                    } catch {
                        // Handled by outer loop restart if still active
                    }
                }

                try await analyzer.start(inputSequence: inputStream)
                await withTaskCancellationHandler {
                    await resultsTask.value
                } onCancel: {
                    resultsTask.cancel()
                    box.stop()
                }
                box.stop()

                if !Task.isCancelled && activeRunID == runID && isEnabledAndRunning {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            } catch {
                box.stop()
                guard !Task.isCancelled && activeRunID == runID && isEnabledAndRunning else { break }
                self.statusNote = "语音引擎重连中…"
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    @available(macOS 26.0, *)
    private func runDictationTranscriberLoop(locale: Locale, box: SpeechAnalyzerFeedBox, runID: UUID) async {
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier(.bcp47).caseInsensitiveCompare(locale.identifier(.bcp47)) == .orderedSame }) {
            _ = try? await AssetInventory.reserve(locale: locale)
        }

        while !Task.isCancelled && activeRunID == runID && isEnabledAndRunning {
            do {
                let transcriber = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    break
                }

                let (inputStream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
                box.start(continuation: continuation, targetFormat: bestFormat)
                self.statusNote = "本地实时转录中"

                let resultsTask = Task { @MainActor [weak self] in
                    do {
                        for try await result in transcriber.results {
                            guard let self, self.activeRunID == runID, self.isEnabledAndRunning else { break }
                            let cleaned = Self.cleanTranscriptText(String(result.text.characters))
                            guard !cleaned.isEmpty else { continue }

                            if result.isFinal {
                                self.commitTextIfNeeded(cleaned)
                                self.livePartialText = ""
                                self.currentUtteranceStartDate = nil
                            } else {
                                if self.currentUtteranceStartDate == nil {
                                    self.currentUtteranceStartDate = Date()
                                }
                                self.livePartialText = cleaned
                            }
                        }
                    } catch {}
                }

                try await analyzer.start(inputSequence: inputStream)
                await withTaskCancellationHandler {
                    await resultsTask.value
                } onCancel: {
                    resultsTask.cancel()
                    box.stop()
                }
                box.stop()

                if !Task.isCancelled && activeRunID == runID && isEnabledAndRunning {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            } catch {
                box.stop()
                guard !Task.isCancelled && activeRunID == runID && isEnabledAndRunning else { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    // MARK: - Legacy SFSpeechRecognizer Fallback (macOS 14–15 or non-SpeechTranscriber locales)

    private func startLegacyRecognizer(localeID: String) {
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: localeID)), rec.isAvailable else {
            permissionState = .unavailable
            statusNote = "当前语言语音识别暂不可用"
            return
        }
        self.legacyRecognizer = rec
        self.statusNote = rec.supportsOnDeviceRecognition ? "本地实时转录中" : "实时转录中"
        beginLegacySession()
    }

    private func beginLegacySession() {
        guard isEnabledAndRunning, let rec = legacyRecognizer, rec.isAvailable else { return }
        tearDownLegacySession()

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if rec.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        req.addsPunctuation = true
        req.taskHint = .dictation

        let token = UUID()
        self.legacySessionToken = token
        legacyFeedBox.activate(request: req)

        legacyTask = rec.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, token == self.legacySessionToken, self.isEnabledAndRunning else { return }
                if let result {
                    let text = Self.cleanTranscriptText(result.bestTranscription.formattedString)
                    if !text.isEmpty {
                        if self.currentUtteranceStartDate == nil {
                            self.currentUtteranceStartDate = Date()
                        }
                        self.livePartialText = text
                    }
                    if result.isFinal {
                        self.commitTextIfNeeded(self.livePartialText)
                        self.livePartialText = ""
                        self.currentUtteranceStartDate = nil
                        self.scheduleLegacyRestart(delay: 0.15)
                        return
                    }
                }
                if error != nil {
                    self.commitTextIfNeeded(self.livePartialText)
                    self.livePartialText = ""
                    self.currentUtteranceStartDate = nil
                    self.scheduleLegacyRestart(delay: 0.8)
                }
            }
        }

        // Roll smoothly at 50s to stay under Apple's 60s limit (never tear down during silence!)
        legacyRollTimer?.invalidate()
        legacyRollTimer = Timer.scheduledTimer(withTimeInterval: 50.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, token == self.legacySessionToken, self.isEnabledAndRunning else { return }
                self.commitTextIfNeeded(self.livePartialText)
                self.livePartialText = ""
                self.currentUtteranceStartDate = nil
                self.scheduleLegacyRestart(delay: 0.1)
            }
        }
    }

    private func scheduleLegacyRestart(delay: TimeInterval) {
        legacyRestartWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabledAndRunning else { return }
                self.beginLegacySession()
            }
        }
        legacyRestartWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func tearDownLegacySession() {
        legacySessionToken = UUID()
        legacyRollTimer?.invalidate()
        legacyRollTimer = nil
        legacyRestartWorkItem?.cancel()
        legacyRestartWorkItem = nil

        let req = legacyFeedBox.deactivate()
        req?.endAudio()
        legacyTask?.cancel()
        legacyTask = nil
    }

    // MARK: - Persistence & Text Cleanup

    private func commitTextIfNeeded(_ rawText: String) {
        let cleaned = Self.cleanTranscriptText(rawText)
        guard !cleaned.isEmpty else { return }

        if let last = currentEntries.last,
           last.text == cleaned,
           Date().timeIntervalSince(last.timestamp) < 2.0 {
            return
        }

        let utteranceDate = currentUtteranceStartDate ?? Date()
        let offset: TimeInterval
        if let segStart = activeSegmentStartDate {
            offset = max(0, utteranceDate.timeIntervalSince(segStart))
        } else {
            offset = 0
        }

        let entry = TranscriptEntry(timestamp: utteranceDate, offsetSeconds: offset, text: cleaned)
        currentEntries.append(entry)

        if let audioURL = activeAudioURL {
            let entriesSnapshot = currentEntries
            onEntriesUpdated?(audioURL, entriesSnapshot)
            DispatchQueue.global(qos: .utility).async {
                TranscriptStorage.save(entriesSnapshot, for: audioURL)
            }
        }
    }

    private static func cleanTranscriptText(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Clean stray ASCII spaces that Apple SpeechTranscriber occasionally inserts before CJK punctuation
        let replacements = [
            (" ，", "，"), (" 。", "。"), (" ？", "？"), (" ！", "！"), (" 、", "、"), (" ：", "："),
            ("， ", "，"), ("。 ", "。"), ("？ ", "？"), ("！ ", "！")
        ]
        for (target, rep) in replacements {
            s = s.replacingOccurrences(of: target, with: rep)
        }
        return s
    }
}
