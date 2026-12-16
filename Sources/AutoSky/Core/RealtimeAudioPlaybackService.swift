import Foundation
import AVFoundation

/// Low-latency streaming player for 24kHz 16-bit signed mono PCM audio chunks
/// returned by Qwen-Omni-Realtime / OpenAI Realtime (`response.audio.delta`).
/// Supports instant barge-in flushing when the user starts speaking.
final class RealtimeAudioPlaybackService {
    static let shared = RealtimeAudioPlaybackService()

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "com.autosky.realtimeAudioPlayback")
    private var isEngineRunning = false
    private var lastAudioEnqueuedAt: Date = .distantPast

    /// True while model audio was recently scheduled, used to suppress speaker-to-mic echo loops.
    var isRecentlyPlaying: Bool {
        Date().timeIntervalSince(lastAudioEnqueuedAt) < 0.45
    }

    private let pcmFormat: AVAudioFormat? = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )

    private init() {}

    func enqueuePCM16Base64(_ base64: String) {
        guard let data = Data(base64Encoded: base64), data.count >= 2 else { return }
        enqueuePCM16Data(data)
    }

    func enqueuePCM16Data(_ data: Data) {
        queue.async { [weak self] in
            guard let self = self, let format = self.pcmFormat else { return }
            self.ensureEngineStarted(format: format)
            guard self.isEngineRunning else { return }

            let sampleCount = data.count / MemoryLayout<Int16>.size
            guard sampleCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
                  let floatChannel = buffer.floatChannelData?[0] else {
                return
            }

            buffer.frameLength = AVAudioFrameCount(sampleCount)
            data.withUnsafeBytes { rawBuf in
                let int16Ptr = rawBuf.bindMemory(to: Int16.self)
                for i in 0..<sampleCount {
                    floatChannel[i] = Float(int16Ptr[i]) / 32768.0
                }
            }

            self.lastAudioEnqueuedAt = Date()
            self.playerNode.scheduleBuffer(buffer, completionHandler: nil)
            if !self.playerNode.isPlaying {
                self.playerNode.play()
            }
        }
    }

    /// Immediately cuts off any queued/playing audio (for barge-in when user starts speaking).
    func flushForBargeIn() {
        queue.async { [weak self] in
            guard let self = self, self.isEngineRunning else { return }
            self.playerNode.stop()
            self.playerNode.reset()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.isEngineRunning {
                self.playerNode.stop()
                self.engine.stop()
                self.isEngineRunning = false
            }
        }
    }

    private func ensureEngineStarted(format: AVAudioFormat) {
        guard !isEngineRunning else { return }
        if !engine.attachedNodes.contains(playerNode) {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
        }
        engine.prepare()
        do {
            try engine.start()
            isEngineRunning = true
        } catch {
            isEngineRunning = false
        }
    }
}
