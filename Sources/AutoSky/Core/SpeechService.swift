import Foundation
import AVFoundation
import Speech

@MainActor
final class SpeechService: NSObject, ObservableObject {
    static let shared = SpeechService()

    @Published var isListening: Bool = false
    @Published var isContinuousMode: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var transcript: String = ""
    @Published var errorMessage: String? = nil

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var ttsTask: Task<Void, Never>?
    private var silenceTimer: Task<Void, Never>?
    private var continuousHandler: ((String) -> Void)?
    private var isPausedForTTS: Bool = false

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Continuous Hands-Free Conversation (All Modes)

    func toggleContinuousConversation(onUtterance: @escaping (String) -> Void) {
        if isContinuousMode || isListening {
            stopContinuousConversation()
        } else {
            startContinuousConversation(onUtterance: onUtterance)
        }
    }

    func startContinuousConversation(onUtterance: @escaping (String) -> Void) {
        stopSpeaking()
        continuousHandler = onUtterance
        isContinuousMode = true
        startListeningInternal(onFinalResult: onUtterance)
    }

    func stopContinuousConversation() {
        isContinuousMode = false
        isPausedForTTS = false
        continuousHandler = nil
        silenceTimer?.cancel()
        silenceTimer = nil
        cleanupAudio()
        stopSpeaking()
    }

    func toggleListening(onFinalResult: @escaping (String) -> Void) {
        toggleContinuousConversation(onUtterance: onUtteranceWrapper(onFinalResult))
    }

    private func onUtteranceWrapper(_ handler: @escaping (String) -> Void) -> (String) -> Void {
        return { text in
            handler(text)
        }
    }

    func stopListening(submitFinal: Bool = false, onFinalResult: ((String) -> Void)? = nil) {
        let capturedText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        silenceTimer?.cancel()
        silenceTimer = nil
        cleanupAudio()
        if submitFinal, !capturedText.isEmpty {
            onFinalResult?(capturedText)
        }
    }

    private func startListeningInternal(onFinalResult: @escaping (String) -> Void) {
        errorMessage = nil
        transcript = ""

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()

        if micStatus != .authorized || speechStatus != .authorized {
            PermissionsManager.shared.requestMicrophoneAndSpeechPermissions()
            errorMessage = "请先授予麦克风与语音识别权限后重试。"
            isContinuousMode = false
            return
        }

        let locale = Locale(identifier: AppConfig.shared.speechLocale)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = "当前语音识别服务不可用。"
            isContinuousMode = false
            return
        }

        cleanupAudio()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isListening = true
        } catch {
            errorMessage = "无法启动麦克风：\(error.localizedDescription)"
            isContinuousMode = false
            cleanupAudio()
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self = self else { return }
                if let result = result {
                    let latest = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latest.isEmpty {
                        self.transcript = latest
                        self.scheduleSilenceAutoCommit(onFinalResult: onFinalResult)
                    }
                    if result.isFinal {
                        self.commitCurrentUtterance(onFinalResult: onFinalResult)
                    }
                }
                if let error = error {
                    // Normal cancellation or timeout during continuous mode -> restart quietly
                    let wasContinuous = self.isContinuousMode
                    let pausedForTTS = self.isPausedForTTS
                    if self.isListening {
                        self.cleanupAudio()
                        if wasContinuous && !pausedForTTS {
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            if self.isContinuousMode && !self.isPausedForTTS, let h = self.continuousHandler {
                                self.startListeningInternal(onFinalResult: h)
                            }
                        } else if !wasContinuous {
                            self.errorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    private func scheduleSilenceAutoCommit(onFinalResult: @escaping (String) -> Void) {
        silenceTimer?.cancel()
        silenceTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000) // 1.1s natural pause -> auto send
            guard let self, !Task.isCancelled, self.isListening else { return }
            self.commitCurrentUtterance(onFinalResult: onFinalResult)
        }
    }

    private func commitCurrentUtterance(onFinalResult: @escaping (String) -> Void) {
        silenceTimer?.cancel()
        silenceTimer = nil
        let finalText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        cleanupAudio()

        if !finalText.isEmpty {
            onFinalResult(finalText)
        }

        // Automatically resume listening in continuous conversation mode (unless paused for TTS)
        if isContinuousMode && !isPausedForTTS {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard let self, self.isContinuousMode, !self.isPausedForTTS, !self.isListening,
                      let handler = self.continuousHandler else { return }
                self.startListeningInternal(onFinalResult: handler)
            }
        }
    }

    private func cleanupAudio() {
        isListening = false
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    // MARK: - Human-Like Neural TTS (Cloud OpenAI-Compatible + Enhanced macOS Fallback)

    func stopSpeaking() {
        ttsTask?.cancel()
        ttsTask = nil
        if let player = audioPlayer, player.isPlaying {
            player.stop()
        }
        audioPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
        resumeListeningAfterTTSIfNeeded()
    }

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stopSpeaking()

        // Pause ASR while speaking so speaker playback does not self-trigger echo
        if isContinuousMode && isListening {
            isPausedForTTS = true
            silenceTimer?.cancel()
            silenceTimer = nil
            cleanupAudio()
        }

        isSpeaking = true
        let config = AppConfig.shared

        if config.ttsProvider == .cloudAPI {
            let rawBase = config.ttsBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseURL = rawBase.isEmpty ? config.httpBaseURL.trimmingCharacters(in: .whitespacesAndNewlines) : rawBase
            let rawKey = config.ttsAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let apiKey = rawKey.isEmpty ? config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) : rawKey

            if let speechURL = Self.speechEndpointURL(from: baseURL), !apiKey.isEmpty {
                let model = config.ttsModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "tts-1" : config.ttsModel
                let voice = config.ttsVoice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "nova" : config.ttsVoice

                ttsTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let audioData = try await Self.fetchCloudTTS(
                            url: speechURL,
                            apiKey: apiKey,
                            model: model,
                            voice: voice,
                            text: trimmed
                        )
                        guard !Task.isCancelled else { return }
                        let player = try AVAudioPlayer(data: audioData)
                        player.delegate = self
                        player.prepareToPlay()
                        self.audioPlayer = player
                        if !player.play() {
                            self.speakWithBestSystemVoice(trimmed)
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        // Seamless fallback to best macOS neural/enhanced voice
                        self.speakWithBestSystemVoice(trimmed)
                    }
                }
                return
            }
        }

        speakWithBestSystemVoice(trimmed)
    }

    private func speakWithBestSystemVoice(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.resolveBestSystemVoice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        utterance.pitchMultiplier = 1.02
        synthesizer.speak(utterance)
    }

    private func resumeListeningAfterTTSIfNeeded() {
        guard isPausedForTTS else { return }
        isPausedForTTS = false
        guard isContinuousMode, !isListening, let handler = continuousHandler else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, self.isContinuousMode, !self.isPausedForTTS, !self.isListening,
                  let h = self.continuousHandler else { return }
            self.startListeningInternal(onFinalResult: h)
        }
    }

    static func availableSystemVoices(for localePrefix: String) -> [AVSpeechSynthesisVoice] {
        let prefix = localePrefix.lowercased().hasPrefix("en") ? "en" : "zh"
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(prefix) }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name < rhs.name
            }
    }

    static func resolveBestSystemVoice() -> AVSpeechSynthesisVoice? {
        let config = AppConfig.shared
        if !config.ttsSystemVoiceID.isEmpty,
           let selected = AVSpeechSynthesisVoice(identifier: config.ttsSystemVoiceID) {
            return selected
        }
        let voices = availableSystemVoices(for: config.speechLocale)
        // Prefer Premium / Enhanced (Siri-grade) voices first, then natural female voices
        if let premium = voices.first(where: { $0.quality == .premium }) { return premium }
        if let enhanced = voices.first(where: { $0.quality == .enhanced }) { return enhanced }
        if let preferred = voices.first(where: {
            let n = $0.name.lowercased()
            return n.contains("shelley") || n.contains("meijia") || n.contains("tingting") || n.contains("samantha")
        }) {
            return preferred
        }
        return voices.first ?? AVSpeechSynthesisVoice(language: config.speechLocale)
    }

    private static func speechEndpointURL(from baseURL: String) -> URL? {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        while raw.hasSuffix("/") { raw.removeLast() }
        for suffix in ["/responses", "/chat/completions", "/audio/speech"] {
            if raw.hasSuffix(suffix) {
                raw = String(raw.dropLast(suffix.count))
            }
        }
        return URL(string: "\(raw)/audio/speech")
    }

    private static func fetchCloudTTS(
        url: URL,
        apiKey: String,
        model: String,
        voice: String,
        text: String
    ) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": model,
            "voice": voice,
            "input": text,
            "response_format": "mp3"
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              data.count > 512 else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

extension SpeechService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.audioPlayer = nil
            self.isSpeaking = false
            self.resumeListeningAfterTTSIfNeeded()
        }
    }
}

extension SpeechService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.resumeListeningAfterTTSIfNeeded()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}
