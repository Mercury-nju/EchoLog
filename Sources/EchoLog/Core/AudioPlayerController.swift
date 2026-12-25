import Foundation
import AVFoundation
import Combine

@MainActor
public final class AudioPlayerController: ObservableObject {
    @Published public private(set) var currentItem: RecordingItem?
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying {
                player?.rate = playbackRate
            }
        }
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    public init() {}

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    public func play(item: RecordingItem, at offsetSeconds: TimeInterval) {
        if currentItem?.id != item.id {
            loadAndPlay(item: item)
        } else if !isPlaying {
            resume()
        }
        seek(to: offsetSeconds)
    }

    public func togglePlay(item: RecordingItem) {
        if currentItem?.id == item.id {
            if isPlaying {
                pause()
            } else {
                resume()
            }
        } else {
            loadAndPlay(item: item)
        }
    }

    public func loadAndPlay(item: RecordingItem) {
        stop()

        let asset = AVURLAsset(url: item.url)
        let playerItem = AVPlayerItem(asset: asset)
        let newPlayer = AVPlayer(playerItem: playerItem)

        self.player = newPlayer
        self.currentItem = item
        self.currentTime = 0
        self.duration = item.duration

        Task {
            if let cmDuration = try? await asset.load(.duration), cmDuration.isNumeric, cmDuration.seconds.isFinite {
                self.duration = max(item.duration, cmDuration.seconds)
            }
        }

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let secs = time.seconds
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.currentTime = 0
                self.player?.seek(to: .zero)
            }
        }

        newPlayer.play()
        newPlayer.rate = playbackRate
        self.isPlaying = true
    }

    public func pause() {
        player?.pause()
        isPlaying = false
    }

    public func resume() {
        guard let player else { return }
        player.play()
        player.rate = playbackRate
        isPlaying = true
    }

    public func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let clamped = max(0, min(seconds, max(duration, 0)))
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
    }

    public func skip(by delta: TimeInterval) {
        seek(to: currentTime + delta)
    }

    public func stop() {
        if let observer = timeObserver, let player = player {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        player = nil
        currentItem = nil
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    public var currentWallClockLabel: String {
        guard let item = currentItem else { return "--:--:--" }
        let wallClock = item.startDate.addingTimeInterval(currentTime)
        return RecordingItem.exactTimeFormatter.string(from: wallClock)
    }
}
