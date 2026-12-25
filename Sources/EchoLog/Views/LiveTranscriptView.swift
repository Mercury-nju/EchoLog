import SwiftUI
import AppKit

public struct LiveTranscriptView: View {
    @ObservedObject public var coordinator: RecordingCoordinator
    @ObservedObject public var settings: AppSettings
    @ObservedObject public var transcriber: LiveTranscriber

    public let onToggleFloatingCaption: () -> Void
    @State private var copiedFeedback = false

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("实时转录")
                        .font(.system(size: 19, weight: .bold))

                    if coordinator.state.isRecording && settings.liveTranscriptionEnabled && transcriber.permissionState == .authorized {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(transcriber.isWaitingForVoice ? Color.blue : Color.red)
                                .frame(width: 7, height: 7)
                            Text(transcriber.statusNote.isEmpty ? "本地实时识别中" : transcriber.statusNote)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }

                Text("纯本地离线识别，文字随录音自动保存并同步 7 天滚动清理")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Picker("", selection: $settings.transcriptionLocale) {
                ForEach(TranscriptionLocaleOption.allCases) { opt in
                    Text(opt.displayName).tag(opt)
                }
            }
            .labelsHidden()
            .frame(width: 145)

            Button {
                onToggleFloatingCaption()
            } label: {
                Label("悬浮字幕", systemImage: "captions.bubble")
            }
            .controlSize(.regular)

            Button {
                copyAllText()
            } label: {
                Label(copiedFeedback ? "已复制" : "复制全文", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
            }
            .controlSize(.regular)
            .disabled(transcriber.currentEntries.isEmpty && transcriber.livePartialText.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var contentArea: some View {
        if !settings.liveTranscriptionEnabled {
            VStack(spacing: 12) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 36))
                    .foregroundStyle(.tertiary)
                Text("实时语音转录已关闭")
                    .font(.system(size: 15, weight: .semibold))
                Button("开启本地实时转录") {
                    settings.liveTranscriptionEnabled = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if transcriber.permissionState == .denied || transcriber.permissionState == .notDetermined {
            VStack(spacing: 12) {
                Image(systemName: "waveform.badge.exclamationmark")
                    .font(.system(size: 38))
                    .foregroundStyle(.orange)
                Text("需要「语音识别」权限才能显示实时文字")
                    .font(.system(size: 15, weight: .semibold))
                Text("EchoLog 使用 macOS 内置本地离线语音引擎，语音数据不会上传至第三方服务器。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                HStack(spacing: 10) {
                    Button("打开系统语音识别设置") {
                        coordinator.openSpeechRecognitionSystemSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("重新检测权限") {
                        coordinator.recheckSpeechPermissionAndStart()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if transcriber.currentEntries.isEmpty && transcriber.livePartialText.isEmpty {
                            VStack(spacing: 10) {
                                LevelMeterView(
                                    meter: coordinator.audioMeter,
                                    isRecording: coordinator.state.isRecording,
                                    barCount: 24
                                )
                                Text(coordinator.state.isRecording ? "正在聆听，开口说话即可看到实时文字…" : "当前录音已暂停，恢复录音后自动开始实时转录")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 90)
                        }

                        ForEach(transcriber.currentEntries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(entry.formattedTime)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 62, alignment: .leading)

                                Text(entry.text)
                                    .font(.system(size: 14.5))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                            .id(entry.id)
                        }

                        if !transcriber.livePartialText.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 6, height: 6)
                                    Text("识别中")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.red)
                                }
                                .frame(width: 62, alignment: .leading)

                                Text(transcriber.livePartialText)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
                            )
                            .id("LIVE_PARTIAL_ROW")
                        }

                        Color.clear
                            .frame(height: 8)
                            .id("BOTTOM_ANCHOR")
                    }
                    .padding(20)
                }
                .onChange(of: transcriber.currentEntries.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                    }
                }
                .onChange(of: transcriber.livePartialText) { _, _ in
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo("BOTTOM_ANCHOR", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func copyAllText() {
        var lines = transcriber.currentEntries.map { "[\($0.formattedTime)] \($0.text)" }
        if !transcriber.livePartialText.isEmpty {
            lines.append(transcriber.livePartialText)
        }
        let full = lines.joined(separator: "\n")
        guard !full.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(full, forType: .string)
        copiedFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedFeedback = false
        }
    }
}
