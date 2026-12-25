import SwiftUI

public struct PlayerBarView: View {
    @ObservedObject public var player: AudioPlayerController
    public let onRevealInFinder: (RecordingItem) -> Void

    @State private var isDraggingSlider = false
    @State private var dragValue: Double = 0

    private let rates: [Float] = [0.75, 1.0, 1.5, 2.0]

    public var body: some View {
        if let item = player.currentItem {
            VStack(spacing: 8) {
                Divider()

                HStack(spacing: 14) {
                    // Playback Controls
                    HStack(spacing: 8) {
                        Button {
                            player.skip(by: -15)
                        } label: {
                            Image(systemName: "gobackward.15")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .help("快退 15 秒")

                        Button {
                            player.togglePlay(item: item)
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.space, modifiers: [])

                        Button {
                            player.skip(by: 15)
                        } label: {
                            Image(systemName: "goforward.15")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .help("快进 15 秒")
                    }

                    // Track Info + Scrubber
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(item.timeRangeLabel)
                                .font(.system(size: 12, weight: .semibold))
                            if !item.note.isEmpty {
                                Text("· \(item.note)")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                Text("对应时间 \(wallClockDisplay(for: item))")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.blue)
                            }
                        }

                        HStack(spacing: 8) {
                            Text(formatTime(isDraggingSlider ? dragValue : player.currentTime))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .trailing)

                            Slider(
                                value: Binding(
                                    get: { isDraggingSlider ? dragValue : player.currentTime },
                                    set: { newValue in
                                        dragValue = newValue
                                        if !isDraggingSlider {
                                            player.seek(to: newValue)
                                        }
                                    }
                                ),
                                in: 0...max(1, player.duration),
                                onEditingChanged: { editing in
                                    isDraggingSlider = editing
                                    if !editing {
                                        player.seek(to: dragValue)
                                    }
                                }
                            )
                            .controlSize(.small)

                            Text(formatTime(player.duration))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .leading)
                        }
                    }

                    // Speed + Utilities
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(rates, id: \.self) { rate in
                                Button {
                                    player.playbackRate = rate
                                } label: {
                                    HStack {
                                        Text(rateLabel(rate))
                                        if player.playbackRate == rate {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text(rateLabel(player.playbackRate))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("倍速播放")

                        Button {
                            onRevealInFinder(item)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 13))
                        }
                        .buttonStyle(.plain)
                        .help("在 Finder 中显示")

                        Button {
                            player.stop()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("关闭播放器")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .padding(.top, 4)
            }
            .background(.ultraThinMaterial)
        }
    }

    private func wallClockDisplay(for item: RecordingItem) -> String {
        let offset = isDraggingSlider ? dragValue : player.currentTime
        let date = item.startDate.addingTimeInterval(offset)
        return RecordingItem.exactTimeFormatter.string(from: date)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func rateLabel(_ rate: Float) -> String {
        if rate == 1.0 { return "1.0x" }
        if rate == 2.0 { return "2.0x" }
        return String(format: "%.2gx", rate)
    }
}
