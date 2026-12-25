import Foundation
import Combine

public enum AudioQuality: String, CaseIterable, Identifiable, Codable {
    case voiceCompact = "voice_compact"
    case voiceClear = "voice_clear"
    case studio = "studio"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .voiceCompact: return "省空间语音 (32 kbps)"
        case .voiceClear: return "清晰人声 (64 kbps)"
        case .studio: return "高品质 (128 kbps)"
        }
    }

    public var bitrate: Int {
        switch self {
        case .voiceCompact: return 32_000
        case .voiceClear: return 64_000
        case .studio: return 128_000
        }
    }

    public var sampleRate: Double {
        switch self {
        case .voiceCompact: return 24_000
        case .voiceClear: return 44_100
        case .studio: return 44_100
        }
    }

    public var estimatedMBPerHour: Double {
        Double(bitrate) / 8.0 * 3600.0 / 1_048_576.0
    }

    public var estimatedGBPerWeek: Double {
        // Estimate based on ~12 active working hours/day
        estimatedMBPerHour * 12.0 * 7.0 / 1024.0
    }
}

public enum MicrophonePreference: String, Codable, Equatable {
    case preferBuiltIn = "prefer_built_in"
    case systemDefault = "system_default"
    case specificDevice = "specific_device"
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let autoRecordEnabled = "autoRecordEnabled"
        static let pauseOnSleep = "pauseOnSleep"
        static let pauseOnScreenLock = "pauseOnScreenLock"
        static let retentionDays = "retentionDays"
        static let protectStarredFromCleanup = "protectStarredFromCleanup"
        static let segmentDurationMinutes = "segmentDurationMinutes"
        static let alignToClockBoundary = "alignToClockBoundary"
        static let audioQuality = "audioQuality"
        static let microphonePreference = "microphonePreference"
        static let selectedMicrophoneUID = "selectedMicrophoneUID"
        static let customStoragePath = "customStoragePath"
        static let liveTranscriptionEnabled = "liveTranscriptionEnabled"
        static let transcriptionLocale = "transcriptionLocale"
    }

    @Published public var autoRecordEnabled: Bool {
        didSet { defaults.set(autoRecordEnabled, forKey: Keys.autoRecordEnabled) }
    }

    @Published public var pauseOnSleep: Bool {
        didSet { defaults.set(pauseOnSleep, forKey: Keys.pauseOnSleep) }
    }

    @Published public var pauseOnScreenLock: Bool {
        didSet { defaults.set(pauseOnScreenLock, forKey: Keys.pauseOnScreenLock) }
    }

    @Published public var retentionDays: Int {
        didSet { defaults.set(retentionDays, forKey: Keys.retentionDays) }
    }

    @Published public var protectStarredFromCleanup: Bool {
        didSet { defaults.set(protectStarredFromCleanup, forKey: Keys.protectStarredFromCleanup) }
    }

    @Published public var segmentDurationMinutes: Int {
        didSet { defaults.set(segmentDurationMinutes, forKey: Keys.segmentDurationMinutes) }
    }

    @Published public var alignToClockBoundary: Bool {
        didSet { defaults.set(alignToClockBoundary, forKey: Keys.alignToClockBoundary) }
    }

    @Published public var audioQuality: AudioQuality {
        didSet { defaults.set(audioQuality.rawValue, forKey: Keys.audioQuality) }
    }

    @Published public var microphonePreference: MicrophonePreference {
        didSet { defaults.set(microphonePreference.rawValue, forKey: Keys.microphonePreference) }
    }

    @Published public var selectedMicrophoneUID: String {
        didSet { defaults.set(selectedMicrophoneUID, forKey: Keys.selectedMicrophoneUID) }
    }

    @Published public var customStoragePath: String {
        didSet { defaults.set(customStoragePath, forKey: Keys.customStoragePath) }
    }

    @Published public var liveTranscriptionEnabled: Bool {
        didSet { defaults.set(liveTranscriptionEnabled, forKey: Keys.liveTranscriptionEnabled) }
    }

    @Published public var transcriptionLocale: TranscriptionLocaleOption {
        didSet { defaults.set(transcriptionLocale.rawValue, forKey: Keys.transcriptionLocale) }
    }

    public static var defaultStorageDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("EchoLog/Recordings", isDirectory: true)
    }

    public var storageDirectory: URL {
        if !customStoragePath.isEmpty {
            return URL(fileURLWithPath: customStoragePath, isDirectory: true)
        }
        return Self.defaultStorageDirectory
    }

    private init() {
        self.autoRecordEnabled = defaults.object(forKey: Keys.autoRecordEnabled) as? Bool ?? true
        self.pauseOnSleep = defaults.object(forKey: Keys.pauseOnSleep) as? Bool ?? true
        self.pauseOnScreenLock = defaults.object(forKey: Keys.pauseOnScreenLock) as? Bool ?? true
        self.retentionDays = defaults.object(forKey: Keys.retentionDays) as? Int ?? 7
        self.protectStarredFromCleanup = defaults.object(forKey: Keys.protectStarredFromCleanup) as? Bool ?? true
        self.segmentDurationMinutes = defaults.object(forKey: Keys.segmentDurationMinutes) as? Int ?? 60
        self.alignToClockBoundary = defaults.object(forKey: Keys.alignToClockBoundary) as? Bool ?? true

        if let qualityRaw = defaults.string(forKey: Keys.audioQuality),
           let quality = AudioQuality(rawValue: qualityRaw) {
            self.audioQuality = quality
        } else {
            self.audioQuality = .voiceCompact
        }

        if let micPrefRaw = defaults.string(forKey: Keys.microphonePreference),
           let micPref = MicrophonePreference(rawValue: micPrefRaw) {
            self.microphonePreference = micPref
        } else {
            self.microphonePreference = .preferBuiltIn
        }

        self.selectedMicrophoneUID = defaults.string(forKey: Keys.selectedMicrophoneUID) ?? ""
        self.customStoragePath = defaults.string(forKey: Keys.customStoragePath) ?? ""
        self.liveTranscriptionEnabled = defaults.object(forKey: Keys.liveTranscriptionEnabled) as? Bool ?? true
        if let localeRaw = defaults.string(forKey: Keys.transcriptionLocale),
           let locale = TranscriptionLocaleOption(rawValue: localeRaw) {
            self.transcriptionLocale = locale
        } else {
            self.transcriptionLocale = .zhCN
        }
    }
}
