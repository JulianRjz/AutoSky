import Foundation
import CoreGraphics

enum ActionType: String, Codable {
    case click
    case doubleClick = "double_click"
    case rightClick = "right_click"
    case move
    case drag
    case type
    case hotkey
    case scroll
    case openApp = "open_app"
    case closeApp = "close_app"
    case openURL = "open_url"
    case annotate
    case wait
    case done
    case askUser = "ask_user"
}

/// Coordinates use a normalized 0...1000 space relative to the primary display
/// so the vision model is resolution- and Retina-independent.
struct NormalizedBox: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    func toScreenRect(screenSize: CGSize) -> CGRect {
        let clampedX = max(0, min(1000, x)) / 1000.0 * screenSize.width
        let clampedY = max(0, min(1000, y)) / 1000.0 * screenSize.height
        let clampedW = max(12, min(1000, width)) / 1000.0 * screenSize.width
        let clampedH = max(12, min(1000, height)) / 1000.0 * screenSize.height
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }
}

struct AgentPlan: Codable {
    let thought: String?
    let plan: [String]?
    let actions: [AgentDecision]

    init(thought: String?, plan: [String]? = nil, actions: [AgentDecision]) {
        self.thought = thought
        self.plan = plan
        self.actions = actions
    }
}

struct AgentDecision: Codable {
    let thought: String
    let action: ActionType
    let elementId: Int?
    let x: Double?
    let y: Double?
    let endX: Double?
    let endY: Double?
    let text: String?
    let keys: [String]?
    let deltaY: Int?
    let duration: Double?
    let label: String?
    let box: NormalizedBox?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case thought, action, x, y, text, keys, duration, label, box, message
        case url, app, direction, dy, delta, amount
        case elementId = "element_id"
        case shortId = "id"
        case endX = "end_x"
        case endY = "end_y"
        case deltaY = "delta_y"
    }

    init(
        thought: String = "",
        action: ActionType,
        elementId: Int? = nil,
        x: Double? = nil,
        y: Double? = nil,
        endX: Double? = nil,
        endY: Double? = nil,
        text: String? = nil,
        keys: [String]? = nil,
        deltaY: Int? = nil,
        duration: Double? = nil,
        label: String? = nil,
        box: NormalizedBox? = nil,
        message: String? = nil
    ) {
        self.thought = thought
        self.action = action
        self.elementId = elementId
        self.x = x
        self.y = y
        self.endX = endX
        self.endY = endY
        self.text = text
        self.keys = keys
        self.deltaY = deltaY
        self.duration = duration
        self.label = label
        self.box = box
        self.message = message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.thought = (try? c.decode(String.self, forKey: .thought)) ?? ""
        self.action = try c.decode(ActionType.self, forKey: .action)
        self.elementId = (try? c.decode(Int.self, forKey: .elementId))
            ?? (try? c.decode(Int.self, forKey: .shortId))
        self.x = try? c.decode(Double.self, forKey: .x)
        self.y = try? c.decode(Double.self, forKey: .y)
        self.endX = try? c.decode(Double.self, forKey: .endX)
        self.endY = try? c.decode(Double.self, forKey: .endY)
        self.text = (try? c.decode(String.self, forKey: .text))
            ?? (try? c.decode(String.self, forKey: .url))
            ?? (try? c.decode(String.self, forKey: .app))
        self.keys = try? c.decode([String].self, forKey: .keys)
        var rawDelta: Int? = try? c.decode(Int.self, forKey: .deltaY)
        if rawDelta == nil, let d = try? c.decode(Double.self, forKey: .deltaY) { rawDelta = Int(d.rounded()) }
        if rawDelta == nil { rawDelta = try? c.decode(Int.self, forKey: .dy) }
        if rawDelta == nil, let d = try? c.decode(Double.self, forKey: .dy) { rawDelta = Int(d.rounded()) }
        if rawDelta == nil { rawDelta = try? c.decode(Int.self, forKey: .delta) }
        if rawDelta == nil { rawDelta = try? c.decode(Int.self, forKey: .amount) }
        let dirStr = (try? c.decode(String.self, forKey: .direction))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let dir = dirStr {
            let mag = max(1, abs(rawDelta ?? 8))
            if dir == "down" || dir == "向下" || dir == "下" {
                self.deltaY = -mag
            } else if dir == "up" || dir == "向上" || dir == "上" {
                self.deltaY = mag
            } else {
                self.deltaY = rawDelta
            }
        } else {
            self.deltaY = rawDelta
        }
        self.duration = try? c.decode(Double.self, forKey: .duration)
        self.label = try? c.decode(String.self, forKey: .label)
        self.box = try? c.decode(NormalizedBox.self, forKey: .box)
        self.message = try? c.decode(String.self, forKey: .message)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(thought, forKey: .thought)
        try c.encode(action, forKey: .action)
        try c.encodeIfPresent(elementId, forKey: .elementId)
        try c.encodeIfPresent(x, forKey: .x)
        try c.encodeIfPresent(y, forKey: .y)
        try c.encodeIfPresent(endX, forKey: .endX)
        try c.encodeIfPresent(endY, forKey: .endY)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(keys, forKey: .keys)
        try c.encodeIfPresent(deltaY, forKey: .deltaY)
        try c.encodeIfPresent(duration, forKey: .duration)
        try c.encodeIfPresent(label, forKey: .label)
        try c.encodeIfPresent(box, forKey: .box)
        try c.encodeIfPresent(message, forKey: .message)
    }

    func targetScreenPoint(screenSize: CGSize) -> CGPoint? {
        // Set-of-Mark exact element_id resolution takes priority over estimated (x, y)
        if let eid = elementId, let node = AccessibilityTreeService.shared.element(forId: eid) {
            let px = Double(node.normX) / 1000.0 * screenSize.width
            let py = Double(node.normY) / 1000.0 * screenSize.height
            return CGPoint(x: px, y: py)
        }
        guard let x = x, let y = y else { return nil }
        let px = max(0, min(1000, x)) / 1000.0 * screenSize.width
        let py = max(0, min(1000, y)) / 1000.0 * screenSize.height
        return CGPoint(x: px, y: py)
    }

    func resolvedScreenRect(screenSize: CGSize) -> CGRect? {
        if let eid = elementId, let node = AccessibilityTreeService.shared.element(forId: eid) {
            let b = NormalizedBox(
                x: Double(node.normRect.minX),
                y: Double(node.normRect.minY),
                width: Double(node.normRect.width),
                height: Double(node.normRect.height)
            )
            return b.toScreenRect(screenSize: screenSize)
        }
        return box?.toScreenRect(screenSize: screenSize)
    }

    func endScreenPoint(screenSize: CGSize) -> CGPoint? {
        guard let endX = endX, let endY = endY else { return nil }
        let px = max(0, min(1000, endX)) / 1000.0 * screenSize.width
        let py = max(0, min(1000, endY)) / 1000.0 * screenSize.height
        return CGPoint(x: px, y: py)
    }

    var shortSummary: String {
        let idTag = elementId.map { " [#\($0)]" } ?? ""
        if let label = label, !label.isEmpty {
            return "\(actionDisplayName)\(idTag) · \(label)"
        }
        if let eid = elementId, let node = AccessibilityTreeService.shared.element(forId: eid) {
            return "\(actionDisplayName) [#\(eid)] · \(node.label)"
        }
        switch action {
        case .click: return "点击目标"
        case .doubleClick: return "双击目标"
        case .rightClick: return "右键点击"
        case .move: return "移动光标"
        case .drag: return "拖拽操作"
        case .type: return "输入「\(text ?? "")」"
        case .hotkey: return "快捷键 \((keys ?? []).joined(separator: "+"))"
        case .scroll: return (deltaY ?? 0) >= 0 ? "向上滚动" : "向下滚动"
        case .openApp: return "打开应用「\(text ?? label ?? "")」"
        case .closeApp: return "关闭应用「\(text ?? label ?? "")」"
        case .openURL: return "打开网址「\(text ?? label ?? "")」"
        case .annotate: return "屏幕标注"
        case .wait: return "等待界面响应"
        case .done: return "任务完成"
        case .askUser: return "需要你的确认"
        }
    }

    var actionDisplayName: String {
        switch action {
        case .click: return "点击"
        case .doubleClick: return "双击"
        case .rightClick: return "右键"
        case .move: return "移动"
        case .drag: return "拖拽"
        case .type: return "输入"
        case .hotkey: return "快捷键"
        case .scroll: return "滚动"
        case .openApp: return "打开应用"
        case .closeApp: return "关闭应用"
        case .openURL: return "打开网页"
        case .annotate: return "标注"
        case .wait: return "等待"
        case .done: return "完成"
        case .askUser: return "询问"
        }
    }
}

struct AgentStepLog: Identifiable {
    let id = UUID()
    let timestamp = Date()
    let stepIndex: Int
    let kind: Kind
    let title: String
    let detail: String

    enum Kind {
        case user
        case thinking
        case action
        case done
        case error
        case system
    }
}

enum AgentStatus: Equatable {
    case idle
    case capturing
    case thinking
    case acting(String)
    case paused
    case waitingUser(String)
    case error(String)

    var label: String {
        switch self {
        case .idle: return "就绪"
        case .capturing: return "观察屏幕..."
        case .thinking: return "规划中..."
        case .acting(let text): return text
        case .paused: return "已暂停"
        case .waitingUser: return "等待回复"
        case .error: return "出错"
        }
    }

    var isActive: Bool {
        switch self {
        case .capturing, .thinking, .acting:
            return true
        default:
            return false
        }
    }
}
