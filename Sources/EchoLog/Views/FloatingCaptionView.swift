import SwiftUI
import AppKit

public struct FloatingCaptionView: View {
    @ObservedObject public var coordinator: RecordingCoordinator
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var transcriber: LiveTranscriber

    public let onOpenLiveWindow: () -> Void
    public let onClose: () -> Void

    @State private var copied = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Compact Top Drag Bar
            HStack(spacing: 8) {
                Circle()
                    .fill(coordinator.state.isRecording ? Color.red : Color.secondary)
                    .frame(width: 7, height: 7)

                Text("EchoLog 实时字幕")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text("· \(settings.transcriptionLocale.displayName)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)

                Spacer()

                Button {
                    copyRecent()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("复制最近文字")

                Button {
                    onOpenLiveWindow()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("打开完整转录窗口")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭悬浮字幕")
            }

            Divider()

            // Scrolling Live Caption Stream
            if transcriber.permissionState == .denied || transcriber.permissionState == .notDetermined {
                HStack {
                    Text("请先授予语音识别权限以开启实时字幕")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("前往授权") {
                        coordinator.openSpeechRecognitionSystemSettings()
                    }
                    .controlSize(.small)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            let recent = Array(transcriber.currentEntries.suffix(6))
                            if recent.isEmpty && transcriber.livePartialText.isEmpty {
                                Text(coordinator.state.isRecording ? "正在聆听，开口说话即可实时显示文字…" : "当前录音已暂停")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(recent) { entry in
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(entry.formattedTime)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                        Text(entry.text)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .id(entry.id)
                                }

                                if !transcriber.livePartialText.isEmpty {
                                    Text(transcriber.livePartialText)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 2)
                                        .id("CAPTION_PARTIAL")
                                }
                            }
                            Color.clear.frame(height: 2).id("CAPTION_BOTTOM")
                        }
                    }
                    .onChange(of: transcriber.currentEntries.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("CAPTION_BOTTOM", anchor: .bottom)
                        }
                    }
                    .onChange(of: transcriber.livePartialText) { _, _ in
                        withAnimation(.easeOut(duration: 0.1)) {
                            proxy.scrollTo("CAPTION_BOTTOM", anchor: .bottom)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minWidth: 360, minHeight: 110)
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    private func copyRecent() {
        var lines = transcriber.currentEntries.suffix(10).map(\.text)
        if !transcriber.livePartialText.isEmpty {
            lines.append(transcriber.livePartialText)
        }
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            copied = false
        }
    }
}
