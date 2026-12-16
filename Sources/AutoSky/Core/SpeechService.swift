import Foundation
import AVFoundation
import Speech

@MainActor
final class SpeechService: ObservableObject {
    static let shared = SpeechService()

    @Published var isListening: Bool = false
    @Published var transcript: String = ""
    @Published var errorMessage: String? = nil

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let synthesizer = AVSpeechSynthesizer()

    private init() {}

    func toggleListening(onFinalResult: @escaping (String) -> Void) {
        if isListening {
            stopListening(submitFinal: true, onFinalResult: onFinalResult)
        } else {
            startListening(onFinalResult: onFinalResult)
        }
    }

    func startListening(onFinalResult: @escaping (String) -> Void) {
        errorMessage = nil
        transcript = ""

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let speechStatus = SFSpeechRecognizer.authorizationStatus()

        if micStatus != .authorized || speechStatus != .authorized {
            PermissionsManager.shared.requestMicrophoneAndSpeechPermissions()
            errorMessage = "请先授予麦克风与语音识别权限后重试。"
            return
        }

        let locale = Locale(identifier: AppConfig.shared.speechLocale)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = "当前语音识别服务不可用。"
            return
        }

        stopListening(submitFinal: false, onFinalResult: nil)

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
            cleanupAudio()
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self = self else { return }
                if let result = result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        let finalText = self.transcript
                        self.cleanupAudio()
                        if !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            onFinalResult(finalText)
                        }
                    }
                }
                if let error = error {
                    if self.isListening {
                        self.errorMessage = error.localizedDescription
                        self.cleanupAudio()
                    }
                }
            }
        }
    }

    func stopListening(submitFinal: Bool = false, onFinalResult: ((String) -> Void)? = nil) {
        let capturedText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanupAudio()
        if submitFinal, !capturedText.isEmpty {
            onFinalResult?(capturedText)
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

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: AppConfig.shared.speechLocale)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synthesizer.speak(utterance)
    }
}
