import Foundation

/// Only user instructions can change these rules. No model output, AX text or OCR is parsed here.
struct TaskRules: Sendable {
  enum Mode { case general, arrows, keyboard, observe }
  private(set) var mode: Mode = .general
  private(set) var keepWindows = false

  init(_ task: String) {
    for part in task.components(separatedBy: "\n用户补充：") {
      let s = part.lowercased().replacingOccurrences(
        of: #"[\s，、,。！!]+"#, with: "", options: .regularExpression)
      func matches(_ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
      }
      if matches("只看|只读不写|仅查看|只观察|仅观察|只读模式|不要操作|禁止操作|donotinteract|observeonly") {
        mode = .observe
      } else if matches(
        "上下左右|左右上下|只用箭头键|用上下键和左右键|↑↓←→|←↑↓→|仅用方向键|只按方向键|用方向键|按方向键|方向键(来)?(操作|控制|移动)|arrowkeys")
      {
        mode = .arrows
      } else if matches("(只|仅)(能|允许)?(使用|用)?键盘|不要(用|使用)?鼠标|禁止鼠标|keyboardonly|nomouse") {
        mode = .keyboard
      } else if matches("改用鼠标|允许鼠标|解除操作限制") {
        mode = .general
      }
      if matches("(不要|别|禁止|不能|不许|不得|请勿)(关闭|关掉|退出)|donotclose") { keepWindows = true }
    }
  }

  func restrictingToArrows() -> Self {
    var restricted = self
    if mode != .observe { restricted.mode = .arrows }
    return restricted
  }

  var instructions: String {
    let allowed: String
    switch mode {
    case .observe:
      allowed = "只观察。用 done 的 message 回答，禁止操作设备。"
    case .arrows:
      allowed = """
        仅允许单次方向键操作。每轮选一个方向，返回 {"action":"hotkey","keys":["up"]} 或 {"action":"hotkey","keys":["down"]} 或 {"action":"hotkey","keys":["left"]} 或 {"action":"hotkey","keys":["right"]}。
        禁止移动鼠标、点击获取焦点、组合键、输入文字或打开应用。方向无效时根据最新画面换方向；持续任务在未结束时继续。
        """
    case .keyboard:
      allowed = "仅允许 hotkey(keys 数组) 和 type(text)，不带坐标，不得用鼠标获取焦点。"
    case .general:
      allowed = """
        允许 hotkey(keys 字符串数组)、type(text)、click/double_click/triple_click/right_click/middle_click/move(x,y)、drag(x,y,end_x,end_y)、
        scroll(x,y,delta_y)、open_app/open_url/close_app(text)、annotate(x,y,label)。
        坐标原点为左上，两轴各归一化为0至1000，按当前画面核对控件中心。若系统提供当前控件编号映射，优先使用 element_id。
        """
    }
    return allowed + (keepWindows ? "\n禁止关闭窗口、标签或应用，包括关闭快捷键和关闭按钮。" : "")
  }

  func decode(_ text: String, compact: Bool = false) -> AgentDecision? {
    if compact && mode == .arrows {
      let word = KeyName.canonical(text)
      switch word {
      case "left", "right", "up", "down": return AgentDecision(action: .hotkey, keys: [word])
      case "wait": return AgentDecision(action: .wait, duration: 0.1)
      case "done": return AgentDecision(action: .done, message: "任务已完成")
      case "ask": return AgentDecision(action: .askUser, message: "请确认目标窗口是否有焦点")
      default: break
      }
    }
    if mode == .arrows,
      let raw = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)),
      raw.count == 1, let direction = raw["action"].map(KeyName.canonical),
      ["up", "down", "left", "right"].contains(direction)
    {
      return AgentDecision(action: .hotkey, keys: [direction])
    }
    guard let plan = RealtimePlan.parse(text), plan.actions.count == 1 else { return nil }
    let d = plan.actions[0]
    guard d.action == .hotkey, let keys = d.keys else { return d }
    return AgentDecision(
      thought: d.thought, action: .hotkey, elementId: d.elementId, x: d.x, y: d.y,
      keys: keys.map(KeyName.canonical), label: d.label, message: d.message)
  }

  func permits(_ d: AgentDecision) -> Bool {
    if [.done, .askUser, .wait].contains(d.action) { return true }
    let keys = (d.keys ?? []).map(KeyName.canonical)
    if d.action == .hotkey && !InputController.supports(keys) { return false }
    if keepWindows {
      if d.action == .closeApp { return false }
      if d.action == .hotkey {
        let modifiers = Set(keys)
        if !modifiers.isDisjoint(with: ["cmd", "command", "meta", "super"]),
          !modifiers.isDisjoint(with: ["w", "q", "escape", "esc"])
        {
          return false
        }
        if modifiers.contains("f4") && !modifiers.isDisjoint(with: ["alt", "option", "opt"]) {
          return false
        }
      }
      if [.click, .doubleClick, .tripleClick, .rightClick, .middleClick].contains(d.action),
        (d.label ?? "").range(
          of: "关闭|退出|close|quit", options: [.regularExpression, .caseInsensitive]) != nil
      {
        return false
      }
    }
    switch mode {
    case .general: return true
    case .observe: return false
    case .keyboard:
      return [.hotkey, .type].contains(d.action) && d.elementId == nil && d.x == nil && d.y == nil
    case .arrows:
      guard d.action == .hotkey, keys.count == 1, d.elementId == nil, d.x == nil, d.y == nil else {
        return false
      }
      return ["up", "down", "left", "right"].contains {
        keys[0] == $0 || keys[0] == "arrow" + $0 || keys[0] == "arrow_" + $0
      }
    }
  }
}

/// Count one outcome per dispatched action, even when multiple lanes observe it.
struct ActionFeedback {
  private var previous: (frame: TrackingFrame, summary: String)?
  private var unchanged = 0
  private var measured = false

  mutating func dispatched(_ action: AgentDecision, before frame: TrackingFrame) {
    let summary =
      action.action == .hotkey
      ? "hotkey " + (action.keys ?? []).joined(separator: "+") : action.action.rawValue
    previous = (frame, summary)
    measured = false
  }

  mutating func observation(_ current: TrackingFrame, compact: Bool = false, includeBefore: Bool = true) -> (
    note: String, before: TrackingFrame?
  ) {
    guard let previous else { return ("", nil) }
    let fraction = LocalTracker.changedFraction(previous.frame, current)
    let stable = fraction < 0.0005
    if !stable { unchanged = 0 } else if !measured { unchanged += 1 }
    measured = true
    let change = stable ? "未检测到明显变化" : "检测到变化，需核实目标区域"
    if compact { return ("\n上一步 \(previous.summary)，\(change)，连续未变 \(unchanged) 次。", nil) }
    if !includeBefore {
      return ("\n上次已调用执行器：\(previous.summary)，\(change)，连续无明显变化 \(unchanged) 次。当前截图为最新状态，无效时调整动作。", nil)
    }
    let note = """

      上次已调用执行器：\(previous.summary)。本轮首帧相对执行前\(change)，连续无明显变化 \(unchanged) 次。
      第1张图为动作前，第2张为当前画面。比较任务相关区域，忽略无关动画。画面改变不代表成功。无效时改用其他允许的动作。
      """
    return (note, previous.frame)
  }
}
