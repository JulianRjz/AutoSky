import Foundation
import AVFoundation

/// Captures live microphone audio via AVAudioEngine and converts it in real time
/// to 16kHz, 16-bit signed integer, mono PCM chunks (~100ms / 3200 bytes) for
/// full-duplex Realtime WebSocket streaming (`input_audio_buffer.append`).
final class RealtimeAudioCaptureService {
    static let shared = RealtimeAudioCaptureService()

    private let audioEngine = AVAudioEngine()
    private let bufferLock = NSLock()
    private var pcmAccumulator = Data()
    private let targetChunkBytes = 3200 // 100ms @ 16kHz * 2 bytes/sample * 1 ch
    private var isRunning: Bool = false

    var onPCMChunk: ((Data) -> Void)?

    private init() {}

    func start() throws {
        stop()

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        guard micStatus == .authorized else {
            Task { @MainActor in
                PermissionsManager.shared.requestMicrophoneAndSpeechPermissions()
            }
            throw NSError(
                domain: "RealtimeAudioCaptureService",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "请先在系统设置中授予 AutoSky 麦克风权限。"]
            )
        }

        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw NSError(
                domain: "RealtimeAudioCaptureService",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "无法创建 16kHz PCM16 音频格式。"]
            )
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(
                domain: "RealtimeAudioCaptureService",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "无法初始化音频重采样器。"]
            )
        }

        bufferLock.lock()
        pcmAccumulator.removeAll(keepingCapacity: true)
        bufferLock.unlock()

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] inputBuffer, _ in
            guard let self = self else { return }
            let ratio = targetFormat.sampleRate / max(1.0, inputFormat.sampleRate)
            let outFrameCapacity = AVAudioFrameCount(max(1, Int(ceil(Double(inputBuffer.frameLength) * ratio)) + 16))
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrameCapacity) else {
                return
            }

            var error: NSError?
            var didProvideInput = false
            let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if didProvideInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvideInput = true
                outStatus.pointee = .haveData
                return inputBuffer
            }

            guard status != .error, error == nil, outBuffer.frameLength > 0,
                  let int16ChannelData = outBuffer.int16ChannelData else {
                return
            }

            let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
            let rawData = Data(bytes: int16ChannelData[0], count: byteCount)

            var chunksToEmit: [Data] = []
            self.bufferLock.lock()
            self.pcmAccumulator.append(rawData)
            while self.pcmAccumulator.count >= self.targetChunkBytes {
                let chunk = self.pcmAccumulator.prefix(self.targetChunkBytes)
                chunksToEmit.append(Data(chunk))
                self.pcmAccumulator.removeFirst(self.targetChunkBytes)
            }
            self.bufferLock.unlock()

            for chunk in chunksToEmit {
                self.onPCMChunk?(chunk)
            }
        }

        audioEngine.prepare()
        try audioEngine.start()
        isRunning = true
    }

    func stop() {
        if isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
            isRunning = false
        }
        bufferLock.lock()
        pcmAccumulator.removeAll(keepingCapacity: false)
        bufferLock.unlock()
    }
}
