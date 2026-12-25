import Foundation
import AVFoundation
import CoreAudio
import CoreMedia
import AudioToolbox

public enum RecorderEngineError: LocalizedError {
    case noInputDevice
    case invalidInputFormat
    case failedToCreateConverter
    case failedToCreateWriter(String)
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noInputDevice:
            return "未检测到可用的麦克风输入设备"
        case .invalidInputFormat:
            return "麦克风音频格式无效"
        case .failedToCreateConverter:
            return "无法初始化音频格式转换器"
        case .failedToCreateWriter(let msg):
            return "无法创建录音文件写入器: \(msg)"
        case .engineStartFailed(let msg):
            return "启动音频采集引擎失败: \(msg)"
        }
    }
}

/// Low-overhead continuous audio recorder powered by AVAudioEngine + fragmented AVAssetWriter.
/// Writes crash-safe .m4a fragments every 15 seconds and supports zero-gap segment rotation.
public final class AudioRecorderEngine {
    public var onAudioLevel: ((Float) -> Void)?
    public var onPCMBuffer: ((AVAudioPCMBuffer, Float) -> Void)?
    public var onConfigurationChanged: (() -> Void)?
    public var onSegmentFinalized: ((URL, Date, TimeInterval) -> Void)?
    public var onError: ((Error) -> Void)?

    private let writeQueue = DispatchQueue(label: "com.echolog.audio.writer", qos: .utility)

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var installedInputFormat: AVAudioFormat?
    private var engineStartUptime: CFAbsoluteTime = 0
    private var currentQuality: AudioQuality = .voiceCompact
    private var activeDeviceID: AudioDeviceID?

    // Protected by writeQueue
    private var assetWriter: AVAssetWriter?
    private var assetWriterInput: AVAssetWriterInput?
    private var cachedFormatDescription: CMAudioFormatDescription?
    private var currentFileURL: URL?
    private var currentSegmentStartDate: Date?
    private var sampleOffset: Int64 = 0
    private var isWriting: Bool = false
    private var lastLevelDispatchTime: CFAbsoluteTime = 0

    public private(set) var isRunning: Bool = false

    public init() {}

    deinit {
        stop(synchronous: true)
    }

    public func start(
        outputURL: URL,
        quality: AudioQuality,
        deviceID: AudioDeviceID?
    ) throws {
        stop(synchronous: true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // Select requested microphone device before querying format
        if let devID = deviceID, devID != 0, let audioUnit = inputNode.audioUnit {
            var mutableDevID = devID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableDevID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                // Non-fatal: falls back to system default
                NSLog("[EchoLog] Warning: Failed to bind input device %u (OSStatus %d), using default", devID, status)
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw RecorderEngineError.invalidInputFormat
        }

        guard let monoTarget = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: quality.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw RecorderEngineError.failedToCreateConverter
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: monoTarget) else {
            throw RecorderEngineError.failedToCreateConverter
        }

        self.engine = engine
        self.converter = converter
        self.targetFormat = monoTarget
        self.installedInputFormat = inputFormat
        self.currentQuality = quality
        self.activeDeviceID = deviceID

        // Prepare writer on writeQueue before starting tap
        var writerError: Error?
        writeQueue.sync {
            do {
                try self.openWriterLocked(outputURL: outputURL, quality: quality, startDate: Date())
            } catch {
                writerError = error
            }
        }
        if let err = writerError {
            self.engine = nil
            throw err
        }

        let tapBufferSize: AVAudioFrameCount = 2048
        inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFormat) { [weak self] buffer, _ in
            self?.handleIncomingAudio(buffer: buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            writeQueue.sync {
                self.finalizeWriterLocked(synchronous: true)
            }
            self.engine = nil
            throw RecorderEngineError.engineStartFailed(error.localizedDescription)
        }

        self.engineStartUptime = CFAbsoluteTimeGetCurrent()
        self.isRunning = true

        // Observe genuine hardware configuration interruptions AFTER engine has started
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning, let currentEngine = self.engine else { return }

            let newFormat = currentEngine.inputNode.outputFormat(forBus: 0)
            let formatUnchanged = self.installedInputFormat.map {
                abs($0.sampleRate - newFormat.sampleRate) < 1.0 && $0.channelCount == newFormat.channelCount
            } ?? false

            // Ignore benign AUHAL notifications triggered by our own SelectDevice / IO activation
            // when the engine is still running and the stream format did not change.
            if currentEngine.isRunning && formatUnchanged {
                return
            }

            let elapsedSinceStart = CFAbsoluteTimeGetCurrent() - self.engineStartUptime
            if currentEngine.isRunning && elapsedSinceStart < 1.5 {
                return
            }

            self.onConfigurationChanged?()
        }
    }

    /// Seamlessly rotates to a new output file without stopping the audio engine (zero gap).
    public func rotateSegment(to newURL: URL) throws {
        guard isRunning else { return }
        let quality = currentQuality
        var rotationError: Error?

        writeQueue.sync {
            let oldWriter = self.assetWriter
            let oldInput = self.assetWriterInput
            let oldURL = self.currentFileURL
            let oldStart = self.currentSegmentStartDate
            let oldSamples = self.sampleOffset
            let sampleRate = self.targetFormat?.sampleRate ?? quality.sampleRate

            self.assetWriter = nil
            self.assetWriterInput = nil
            self.currentFileURL = nil
            self.currentSegmentStartDate = nil
            self.sampleOffset = 0
            self.isWriting = false

            // Finalize previous writer asynchronously so the audio tap never stalls
            if let writer = oldWriter, let input = oldInput {
                input.markAsFinished()
                let duration = Double(oldSamples) / max(1.0, sampleRate)
                writer.finishWriting { [weak self] in
                    if let url = oldURL, let start = oldStart {
                        self?.onSegmentFinalized?(url, start, duration)
                    }
                }
            }

            do {
                try self.openWriterLocked(outputURL: newURL, quality: quality, startDate: Date())
            } catch {
                rotationError = error
            }
        }

        if let err = rotationError {
            throw err
        }
    }

    public func stop(synchronous: Bool = false) {
        isRunning = false

        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }

        if let engine = engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }

        converter = nil

        if synchronous {
            writeQueue.sync {
                self.finalizeWriterLocked(synchronous: true)
            }
        } else {
            writeQueue.async {
                self.finalizeWriterLocked(synchronous: false)
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.onAudioLevel?(0)
        }
    }

    // MARK: - Writer Management (writeQueue only)

    private func openWriterLocked(outputURL: URL, quality: AudioQuality, startDate: Date) throws {
        let dir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .m4a)
        } catch {
            throw RecorderEngineError.failedToCreateWriter(error.localizedDescription)
        }

        // Flush playable MP4 fragments every 15s for crash & power-loss resilience
        writer.movieFragmentInterval = CMTime(seconds: 15, preferredTimescale: 600)

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: quality.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: quality.bitrate
        ]

        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true

        guard writer.canAdd(input) else {
            throw RecorderEngineError.failedToCreateWriter("AVAssetWriter cannot accept audio input")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw RecorderEngineError.failedToCreateWriter(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        self.assetWriter = writer
        self.assetWriterInput = input
        self.cachedFormatDescription = nil
        self.currentFileURL = outputURL
        self.currentSegmentStartDate = startDate
        self.sampleOffset = 0
        self.isWriting = true
    }

    private func finalizeWriterLocked(synchronous: Bool) {
        guard let writer = assetWriter, let input = assetWriterInput else {
            isWriting = false
            return
        }

        let finishedURL = currentFileURL
        let finishedStart = currentSegmentStartDate
        let writtenSamples = sampleOffset
        let duration = Double(writtenSamples) / max(1.0, targetFormat?.sampleRate ?? currentQuality.sampleRate)

        assetWriter = nil
        assetWriterInput = nil
        cachedFormatDescription = nil
        currentFileURL = nil
        currentSegmentStartDate = nil
        sampleOffset = 0
        isWriting = false

        if writer.status == .writing {
            if writtenSamples == 0 {
                // No audio samples were written yet; cancel and discard empty 0-byte file
                writer.cancelWriting()
                if let url = finishedURL {
                    try? FileManager.default.removeItem(at: url)
                }
                return
            }

            input.markAsFinished()
            if synchronous {
                let sem = DispatchSemaphore(value: 0)
                writer.finishWriting {
                    sem.signal()
                }
                _ = sem.wait(timeout: .now() + 3.0)
                if let url = finishedURL, let start = finishedStart {
                    onSegmentFinalized?(url, start, duration)
                }
            } else {
                writer.finishWriting { [weak self] in
                    if let url = finishedURL, let start = finishedStart {
                        self?.onSegmentFinalized?(url, start, duration)
                    }
                }
            }
        }
    }

    // MARK: - Audio Processing

    private func handleIncomingAudio(buffer: AVAudioPCMBuffer) {
        guard let converter = self.converter,
              let targetFormat = self.targetFormat,
              buffer.frameLength > 0 else {
            return
        }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64
        guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            return
        }

        var error: NSError?
        var supplied = false
        let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil, convertedBuffer.frameLength > 0 else {
            return
        }

        // Compute normalized dB level and forward converted PCM to live transcriber
        let level = computeNormalizedLevel(from: convertedBuffer)
        onPCMBuffer?(convertedBuffer, level)

        // Throttle UI level meter dispatch to ~15 FPS
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastLevelDispatchTime >= 0.066 {
            lastLevelDispatchTime = now
            DispatchQueue.main.async { [weak self] in
                self?.onAudioLevel?(level)
            }
        }

        // Extract raw Float32 samples into owned Data before dispatching to writeQueue
        let frameCount = Int(convertedBuffer.frameLength)
        guard let channelData = convertedBuffer.floatChannelData?[0] else { return }
        let byteCount = frameCount * MemoryLayout<Float>.size
        let sampleData = Data(bytes: channelData, count: byteCount)
        let sampleRate = targetFormat.sampleRate
        let asbd = targetFormat.streamDescription.pointee

        writeQueue.async { [weak self] in
            self?.appendSampleDataLocked(
                sampleData,
                frameCount: frameCount,
                sampleRate: sampleRate,
                asbd: asbd
            )
        }
    }

    private func appendSampleDataLocked(
        _ data: Data,
        frameCount: Int,
        sampleRate: Double,
        asbd: AudioStreamBasicDescription
    ) {
        guard isWriting,
              let writer = assetWriter,
              let input = assetWriterInput,
              writer.status == .writing else {
            return
        }

        guard input.isReadyForMoreMediaData else { return }

        guard let sampleBuffer = createCMSampleBuffer(
            from: data,
            frameCount: frameCount,
            sampleRate: sampleRate,
            asbd: asbd,
            presentationSampleOffset: sampleOffset
        ) else {
            return
        }

        if input.append(sampleBuffer) {
            sampleOffset += Int64(frameCount)
        } else if let writerErr = writer.error {
            isWriting = false
            DispatchQueue.main.async { [weak self] in
                self?.onError?(writerErr)
            }
        }
    }

    private func createCMSampleBuffer(
        from data: Data,
        frameCount: Int,
        sampleRate: Double,
        asbd: AudioStreamBasicDescription,
        presentationSampleOffset: Int64
    ) -> CMSampleBuffer? {
        let formatDescription: CMAudioFormatDescription
        if let cached = cachedFormatDescription {
            formatDescription = cached
        } else {
            var mutableASBD = asbd
            var created: CMAudioFormatDescription?
            let fmtStatus = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &mutableASBD,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &created
            )
            guard fmtStatus == noErr, let validDesc = created else { return nil }
            cachedFormatDescription = validDesc
            formatDescription = validDesc
        }

        var blockBuffer: CMBlockBuffer?
        let byteCount = data.count
        let bbStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard bbStatus == kCMBlockBufferNoErr, let validBlockBuffer = blockBuffer else { return nil }

        let replaceStatus = data.withUnsafeBytes { rawBuf -> OSStatus in
            guard let baseAddr = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddr,
                blockBuffer: validBlockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return nil }

        let pts = CMTime(value: presentationSampleOffset, timescale: CMTimeScale(sampleRate))
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: validBlockBuffer,
            formatDescription: formatDescription,
            sampleCount: CMItemCount(frameCount),
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr else { return nil }
        return sampleBuffer
    }

    private func computeNormalizedLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }

        var sumSquares: Float = 0
        // Stride by 2 for ultra-low CPU cost
        var i = 0
        var samples = 0
        while i < count {
            let v = data[i]
            sumSquares += v * v
            samples += 1
            i += 2
        }
        let rms = sqrt(sumSquares / Float(max(1, samples)))
        let db = 20.0 * log10(max(rms, 0.00001))
        let minDb: Float = -55.0
        let normalized = (db - minDb) / -minDb
        return max(0, min(1, normalized))
    }
}
