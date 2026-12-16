import Foundation
import Combine

enum PlanningEffort: String, CaseIterable, Identifiable {
    case none = "none"
    case low = "low"
    case medium = "medium"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "极速（无思考）"
        case .low: return "标准规划（推荐）"
        case .medium: return "深度规划（复杂任务）"
        }
    }
}

enum HTTPAPIProtocol: String, CaseIterable, Identifiable {
    case auto = "auto"
    case responses = "responses"
    case chatCompletions = "chat_completions"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自动识别"
        case .responses: return "/v1/responses"
        case .chatCompletions: return "/v1/chat/completions"
        }
    }
}

enum TransportEngineMode: String, CaseIterable, Identifiable {
    case httpResponses = "http_responses"
    case chatgptPlan = "chatgpt_plan"
    case omniRealtime = "omni_realtime"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .httpResponses:
            return "HTTP Responses SSE（OpenAI / 兼容 API）"
        case .chatgptPlan:
            return "ChatGPT 订阅（免 API Key · 本机 Codex CLI）"
        case .omniRealtime:
            return "Qwen Omni Realtime 全双工（WebSocket 语音+视频）"
        }
    }

    var shortBadge: String {
        switch self {
        case .httpResponses: return "Responses SSE"
        case .chatgptPlan: return "ChatGPT Plan"
        case .omniRealtime: return "Realtime"
        }
    }
}

@MainActor
final class AppConfig: ObservableObject {
    static let shared = AppConfig()

    private let defaults = UserDefaults.standard

    @Published var apiKey: String {
        didSet { defaults.set(apiKey, forKey: "autosky.apiKey") }
    }
    @Published var maxSteps: Int {
        didSet { defaults.set(maxSteps, forKey: "autosky.maxSteps") }
    }
    @Published var stepDelaySeconds: Double {
        didSet { defaults.set(stepDelaySeconds, forKey: "autosky.stepDelaySeconds") }
    }
    @Published var imageMaxDimension: Int {
        didSet { defaults.set(imageMaxDimension, forKey: "autosky.imageMaxDimension") }
    }
    @Published var jpegQuality: Double {
        didSet { defaults.set(jpegQuality, forKey: "autosky.jpegQuality") }
    }
    @Published var speakResponses: Bool {
        didSet { defaults.set(speakResponses, forKey: "autosky.speakResponses") }
    }
    @Published var showOverlayAnnotations: Bool {
        didSet { defaults.set(showOverlayAnnotations, forKey: "autosky.showOverlayAnnotations") }
    }
    @Published var speechLocale: String {
        didSet { defaults.set(speechLocale, forKey: "autosky.speechLocale") }
    }
    @Published var streamFPS: Double {
        didSet { defaults.set(streamFPS, forKey: "autosky.streamFPS") }
    }
    @Published var mouseOverrideEnabled: Bool {
        didSet { defaults.set(mouseOverrideEnabled, forKey: "autosky.mouseOverrideEnabled") }
    }
    @Published var engineMode: TransportEngineMode {
        didSet { defaults.set(engineMode.rawValue, forKey: "autosky.engineMode") }
    }
    @Published var httpBaseURL: String {
        didSet { defaults.set(httpBaseURL, forKey: "autosky.baseURL") }
    }
    @Published var httpModel: String {
        didSet { defaults.set(httpModel, forKey: "autosky.httpModel") }
    }
    @Published var httpAPIProtocol: HTTPAPIProtocol {
        didSet { defaults.set(httpAPIProtocol.rawValue, forKey: "autosky.httpAPIProtocol") }
    }
    @Published var planningEffort: PlanningEffort {
        didSet { defaults.set(planningEffort.rawValue, forKey: "autosky.planningEffort") }
    }
    @Published var codexModel: String {
        didSet { defaults.set(codexModel, forKey: "autosky.codexModel") }
    }
    @Published var codexEffort: String {
        didSet { defaults.set(codexEffort, forKey: "autosky.codexEffort") }
    }
    @Published var realtimeWSURL: String {
        didSet { defaults.set(realtimeWSURL, forKey: "autosky.realtimeWSURL") }
    }
    @Published var realtimeModel: String {
        didSet { defaults.set(realtimeModel, forKey: "autosky.realtimeModel") }
    }
    @Published var fastMode: Bool {
        didSet { defaults.set(fastMode, forKey: "autosky.fastMode") }
    }
    @Published var useAccessibilityTree: Bool {
        didSet { defaults.set(useAccessibilityTree, forKey: "autosky.useAccessibilityTree") }
    }

    private init() {
        self.apiKey = defaults.string(forKey: "autosky.apiKey") ?? ""

        let savedSteps = defaults.integer(forKey: "autosky.maxSteps")
        self.maxSteps = savedSteps > 0 ? savedSteps : 25

        let savedDelay = defaults.object(forKey: "autosky.stepDelaySeconds") as? Double
        self.stepDelaySeconds = savedDelay ?? 0.15

        let savedDim = defaults.integer(forKey: "autosky.imageMaxDimension")
        self.imageMaxDimension = savedDim > 0 ? savedDim : 1024

        let savedQuality = defaults.object(forKey: "autosky.jpegQuality") as? Double
        self.jpegQuality = savedQuality ?? 0.58

        if defaults.object(forKey: "autosky.speakResponses") != nil {
            self.speakResponses = defaults.bool(forKey: "autosky.speakResponses")
        } else {
            self.speakResponses = false
        }

        if defaults.object(forKey: "autosky.showOverlayAnnotations") != nil {
            self.showOverlayAnnotations = defaults.bool(forKey: "autosky.showOverlayAnnotations")
        } else {
            self.showOverlayAnnotations = true
        }

        self.speechLocale = defaults.string(forKey: "autosky.speechLocale") ?? "zh-CN"

        let savedFPS = defaults.object(forKey: "autosky.streamFPS") as? Double
        self.streamFPS = savedFPS ?? 3.5


        if defaults.object(forKey: "autosky.mouseOverrideEnabled") != nil {
            self.mouseOverrideEnabled = defaults.bool(forKey: "autosky.mouseOverrideEnabled")
        } else {
            self.mouseOverrideEnabled = true
        }

        let savedMode = defaults.string(forKey: "autosky.engineMode") ?? TransportEngineMode.httpResponses.rawValue
        self.engineMode = TransportEngineMode(rawValue: savedMode) ?? .httpResponses
        self.httpBaseURL = defaults.string(forKey: "autosky.baseURL") ?? "https://api.openai.com/v1"
        self.httpModel = defaults.string(forKey: "autosky.httpModel") ?? "gpt-4.1"
        let savedProto = defaults.string(forKey: "autosky.httpAPIProtocol") ?? HTTPAPIProtocol.auto.rawValue
        self.httpAPIProtocol = HTTPAPIProtocol(rawValue: savedProto) ?? .auto
        let savedEffort = defaults.string(forKey: "autosky.planningEffort") ?? PlanningEffort.low.rawValue
        self.planningEffort = PlanningEffort(rawValue: savedEffort) ?? .low
        self.codexModel = defaults.string(forKey: "autosky.codexModel") ?? ""
        self.codexEffort = defaults.string(forKey: "autosky.codexEffort") ?? "low"

        let savedWS = defaults.string(forKey: "autosky.realtimeWSURL")
        if let savedWS = savedWS, !savedWS.isEmpty {
            self.realtimeWSURL = savedWS
        } else {
            self.realtimeWSURL = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
        }
        self.realtimeModel = defaults.string(forKey: "autosky.realtimeModel") ?? "qwen-omni-turbo-realtime"

        if defaults.object(forKey: "autosky.fastMode") != nil {
            self.fastMode = defaults.bool(forKey: "autosky.fastMode")
        } else {
            self.fastMode = true
        }

        if defaults.object(forKey: "autosky.useAccessibilityTree") != nil {
            self.useAccessibilityTree = defaults.bool(forKey: "autosky.useAccessibilityTree")
        } else {
            self.useAccessibilityTree = true
        }
    }

}
