import CoreGraphics
import Foundation

@main
struct DualChecks {
  static func frame(_ i: Int, _ positions: [Int]) -> TrackingFrame {
    var pixels = [UInt32](repeating: 0xff22_2222, count: 400 * 400)
    for x in positions {
      for dy in -10...10 {
        for dx in -10...10 {
          pixels[(200 + dy) * 400 + x + dx] = dx * dx + dy * dy < 100 ? 0xffff_3030 : 0xffee_eeee
        }
      }
    }
    return TrackingFrame(
      time: Double(i), width: 400, height: 400, stride: 1600,
      pixels: pixels.withUnsafeBytes { Data($0) })
  }
  static let directionTask = "玩这个2048游戏，上下左右来操作"

  static func rulesChecks(_ first: TrackingFrame, _ changed: TrackingFrame) {
    precondition(TilePolicy.requestsPlay("玩这个游戏"))
    precondition(!TilePolicy.requestsPlay("玩这个游戏到500分"))
    let general = TaskRules("玩这个游戏")
    for (raw, key) in [("左方向键", "left"), ("右方向键", "right"), ("↓", "down"), ("向上键", "up")] {
      let action = general.decode("{\"action\":\"hotkey\",\"keys\":[\"\(raw)\"]}")
      precondition(action?.keys == [key] && general.permits(action!))
    }
    precondition(!general.permits(AgentDecision(action: .hotkey, keys: ["unknown"])))
    precondition(!general.permits(AgentDecision(action: .hotkey, keys: ["unknown", "q"])))
    let rules = TaskRules(directionTask)
    precondition(rules.decode(#"{"action":"left"}"#)?.keys == ["left"])
    precondition(rules.decode(#"{"action":"left","keys":["cmd"]}"#) == nil)
    precondition(TaskRules("").decode(#"{"action":"left"}"#) == nil)
    let click = AgentDecision(action: .click, x: 500, y: 500)
    let arrow = AgentDecision(action: .hotkey, keys: ["right"])
    for text in [directionTask, "用方向键玩游戏", "只用上下左右", "使用上、下、左、右键", "use arrow keys"] {
      let constraint = TaskRules(text)
      precondition(
        constraint.mode == .arrows && constraint.permits(arrow) && !constraint.permits(click))
    }
    for key in ["up", "down", "left", "right", "ArrowLeft", "arrow_down"] {
      precondition(rules.permits(AgentDecision(action: .hotkey, keys: [key])))
    }
    for action in [
      click, AgentDecision(action: .move, x: 2, y: 3), AgentDecision(action: .type, text: "foo"),
      AgentDecision(action: .hotkey, keys: ["cmd", "up"]),
      AgentDecision(action: .hotkey, keys: ["up", "up"]),
      AgentDecision(action: .hotkey, keys: ["enter"]), AgentDecision(action: .openApp, text: "A"),
    ] {
      precondition(!rules.permits(action))
    }
    let observe = TaskRules("只看不要操作")
    precondition(
      !observe.permits(arrow) && !observe.permits(click)
        && observe.permits(AgentDecision(action: .done)))
    let keyboard = TaskRules("只使用键盘")
    precondition(keyboard.permits(arrow) && !keyboard.permits(click))
    precondition(!keyboard.permits(AgentDecision(action: .type, x: 20, y: 30, text: "a")))
    let keep = TaskRules("不要关闭窗口")
    precondition(!keep.permits(AgentDecision(action: .closeApp, text: "A")))
    precondition(!keep.permits(AgentDecision(action: .hotkey, keys: ["command", "w"])))
    precondition(!TaskRules(directionTask + "\n用户补充：继续").permits(click))
    precondition(TaskRules("请点击按钮").permits(click))
    var feedback = ActionFeedback()
    precondition(feedback.observation(first).before == nil)
    feedback.dispatched(arrow, before: first)
    for _ in 0..<4 {
      let observation = feedback.observation(first)
      precondition(
        observation.note.contains("连续无明显变化 1 次") && observation.before?.time == first.time)
    }
    feedback.dispatched(arrow, before: first)
    precondition(feedback.observation(first).note.contains("连续无明显变化 2 次"))
    precondition(feedback.observation(changed).note.contains("连续无明显变化 0 次"))
    print(
      "PASS original 2048 prompt, allowed arrows, denied mouse, observe, keyboard, keep windows and feedback"
    )
  }

  // Draw a synthetic board locally. The live test never captures the user's desktop.
  static func board(_ cells: [Int]) -> TrackingFrame {
    var pixels = [UInt32](repeating: 0xffbb_ada0, count: 400 * 400)
    let digits = [
      2: ["111", "001", "111", "100", "111"], 4: ["101", "101", "111", "001", "001"],
      8: ["111", "101", "111", "101", "111"],
    ]
    for (i, value) in cells.enumerated() {
      for y in 4..<96 {
        for x in 4..<96 {
          var color: UInt32 = value == 0 ? 0xffcd_c1b4 : 0xffee_e4da
          if let shape = digits[value], (35..<65).contains(x), (25..<75).contains(y),
            Array(shape[(y - 25) / 10])[(x - 35) / 10] == "1"
          {
            color = 0xff55_4d44
          }
          pixels[(i / 4 * 100 + y) * 400 + i % 4 * 100 + x] = color
        }
      }
    }
    return TrackingFrame(
      time: 1, width: 400, height: 400, stride: 1600, pixels: pixels.withUnsafeBytes { Data($0) })
  }

  static func checkGatewayKeys(_ client: DeepSeekVision) async throws {
    let rules = TaskRules(directionTask)
    let old = board([2, 2, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    let new = board([4, 0, 0, 0, 4, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0])
    var feedback = ActionFeedback()
    feedback.dispatched(AgentDecision(action: .hotkey, keys: ["left"]), before: old)
    let obs = feedback.observation(new)
    var events = [CGEventType]()
    let input = InputController { events.append($0.type) }
    for observation in [("", nil as TrackingFrame?), (obs.note, obs.before)] {
      let action = try await client.decide(
        observation.1 == nil ? old : new,
        prompt: "用户任务：" + directionTask + observation.0, rules: rules, before: observation.1)
      guard action.action == .hotkey, rules.permits(action), let keys = action.keys else {
        throw VisionFailure("未生成方向键：\(action.action)")
      }
      await input.pressHotkey(keys)
      print("PASS live synthetic board", observation.1 == nil ? "first" : "before/after", keys)
    }
    precondition(events == [.keyDown, .keyUp, .keyDown, .keyUp])
  }

  actor Counter {
    var count = 0
    func add() { count += 1 }
  }
  static func main() async throws {
    let first = frame(1, [200])
    rulesChecks(first, frame(2, [220]))
    let path = (2...16).map { frame($0, [200 + ($0 - 1) * 6]) }
    let click = AgentDecision(action: .click, x: 500, y: 500)
    for action in [
      click, AgentDecision(action: .type, text: "hello"),
      AgentDecision(action: .hotkey, keys: ["return"]),
    ] {
      var recovery = RepeatRecovery()
      let delays = try (0..<4).map { _ in try recovery.delay(for: action, frame: first) }
      precondition(delays == [nil, 250_000_000, 750_000_000, 0])
      precondition(!recovery.feedback(for: first).isEmpty)
      precondition(recovery.feedback(for: path[0]).isEmpty)
      let next = try recovery.delay(for: action, frame: path[0])
      precondition(next == nil)
    }
    var recovery = RepeatRecovery()
    let arrow = AgentDecision(action: .hotkey, keys: ["right"])
    let delays = try (0..<6).map { _ in try recovery.delay(for: arrow, frame: first) }
    precondition(delays == [nil, 250_000_000, nil, 250_000_000, 750_000_000, 0])
    print("PASS duplicate suppression, re-observation, bounded arrow retry, automatic recovery")
    let general = TaskRules("填写当前表单")
    let valid = #"{ "actions": [{"action":"type","element_id":1,"text":"Alice"},{"action":"type","element_id":2,"text":"Shanghai"},{"action":"click","element_id":3}] }"#
    let program = ActionProgram.decode(valid, rules: general, compact: false, allowProgram: true)
    precondition(program?.actions.count == 3)
    precondition(program?.actions.map(\.elementId) == [1,2,3])
    precondition(ActionProgram.decode(valid, rules: general, compact: false, allowProgram: false)?.actions.count == 1)
    let mixed = #"[{"action":"click","element_id":1},{"action":"click","x":100,"y":100},{"action":"type","element_id":2,"text":"x"}]"#
    precondition(ActionProgram.decode(mixed, rules: general, compact: false, allowProgram: true)?.actions.count == 1)
    let coordinate = #"[{"action":"click","x":500,"y":500},{"action":"wait","duration":1.5}]"#
    precondition(ActionProgram.decode(coordinate, rules: general, compact: false, allowProgram: true)?.actions.count == 1)
    let duplicate = #"[{"action":"click","element_id":1},{"action":"click","element_id":1}]"#
    precondition(ActionProgram.decode(duplicate, rules: general, compact: false, allowProgram: true)?.actions.count == 1)
    precondition(ActionProgram.decode(valid, rules: TaskRules("只用方向键"), compact: true, allowProgram: true) == nil)
    print("PASS general form program, truncation at ungrounded action, duplicate and user constraint rejection")

    let start = LiveFramePump.now
    let result = TrackedAction.verify(click, source: first, frames: path, lane: 0)
    print("15 frames", (LiveFramePump.now - start) * 1000, "ms", result?.decision.x as Any)
    precondition(result?.decision.x == 725)
    precondition(TrackedAction.verify(click, source: first, frames: [frame(2, [])], lane: 0) == nil)
    precondition(
      TrackedAction.verify(click, source: first, frames: [frame(2, [186, 214])], lane: 0) == nil)
    precondition(TrackedAction.verify(click, source: first, frames: [first], lane: 0) != nil)
    precondition(
      TrackedAction.verify(
        AgentDecision(action: .hotkey, keys: ["up"]), source: first, frames: path, lane: 0) == nil)
    let rules = TaskRules(directionTask)
    precondition(LocalTracker.changedFraction(first, path.last!) > 0.002)
    precondition(
      TrackedAction.verify(arrow, source: first, frames: path, lane: 0, rules: rules) != nil)
    precondition(
      TrackedAction.verify(click, source: first, frames: path, lane: 0, rules: rules) == nil)
    let shortcut = AgentDecision(action: .hotkey, keys: ["cmd", "right"])
    precondition(
      TrackedAction.verify(shortcut, source: first, frames: path, lane: 0, rules: rules) == nil)
    let replaced = board(Array(repeating: 4, count: 16))
    precondition(
      TrackedAction.verify(arrow, source: first, frames: [replaced], lane: 0, rules: rules) == nil)
    print("PASS animated frame accepts single arrow only, rejects new scene and modified keys")
    let calls = Counter()
    let win = try await VisionRace.choose(
      first: first, next: { frame(Int($0) + 1, [201 + Int($0)]) },
      infer: { f in
        await calls.add()
        try await Task.sleep(nanoseconds: f.time == 4 ? 40_000_000 : 600_000_000)
        return click
      }, validate: { d, f, lane in TrackedAction.verify(d, source: f, frames: [], lane: lane) })
    let total = await calls.count
    precondition(total == 4 && win?.lane == 3)
    let staticCalls = Counter()
    let stationary = try await VisionRace.choose(
      first: first, next: { frame(Int($0) + 1, [200]) },
      infer: { _ in
        await staticCalls.add()
        try await Task.sleep(nanoseconds: 380_000_000)
        return click
      }, validate: { d, f, lane in TrackedAction.verify(d, source: f, frames: [], lane: lane) })
    let count = await staticCalls.count
    precondition(count == 1 && stationary?.lane == 0)
    let stale = try await VisionRace.choose(
      first: first, next: { $0 == 1 ? frame(2, [206]) : nil },
      infer: { f in
        if f.time == 1 { try await Task.sleep(nanoseconds: 240_000_000) }
        return click
      },
      validate: { _, _, lane in
        // A newer invalid proposal must not suppress an older, still verifiable target.
        return lane == 0 ? TrackedAction.verify(click, source: first, frames: [], lane: lane) : nil
      })
    precondition(stale?.lane == 0)
    let task = Task {
      try await VisionRace.choose(
        first: first, next: { _ in nil },
        infer: { _ in
          try await Task.sleep(nanoseconds: 200_000_000)
          return click
        }, validate: { _, _, _ in fatalError("cancelled action") })
    }
    task.cancel()
    do {
      _ = try await task.value
      fatalError("missing cancellation")
    } catch is CancellationError {}
    print("PASS tracking, disappearance, ambiguity, stale key, four lanes, cancellation")
    var clicks: [CGPoint] = []
    let sink = InputController { event in
      if event.type == .leftMouseDown { clicks.append(event.location) }
    }
    let size = CGSize(width: 400, height: 400)
    await sink.click(at: result!.decision.targetScreenPoint(screenSize: size)!)
    precondition(clicks == [CGPoint(x: 290, y: 200)])
    print("PASS static frame deduplication, late response rejection, isolated click at (290,200)")
    if CommandLine.arguments.contains("--live") {
      let cfg = UserDefaults(suiteName: "com.autosky.macos")!
      let client = try DeepSeekVision(
        base: cfg.string(forKey: "autosky.baseURL") ?? "",
        key: cfg.string(forKey: "autosky.apiKey") ?? "")
      defer { client.close() }
      try await client.test()
      try await checkGatewayKeys(client)
      let started = LiveFramePump.now
      let sent = Counter()
      let live = try await VisionRace.choose(
        first: first, next: { frame(Int($0) + 1, [200 + Int($0) * 6]) },
        infer: { f in
          await sent.add()
          return try await client.decide(f, prompt: "请点击画面中唯一红色圆点的中心，只输出 click 动作和归一化 x,y。")
        },
        validate: { d, f, lane in
          print("model", lane, d.action, d.x as Any, d.y as Any)
          guard d.action == .click else { return nil }
          return TrackedAction.verify(
            d, source: f, frames: path.filter { $0.time > f.time }, lane: lane)
        })
      print(
        "gateway requests", await sent.count, "elapsed ms",
        Int((LiveFramePump.now - started) * 1000), "corrected", live?.decision.x as Any,
        live?.decision.y as Any)
      guard let p = live?.decision, abs((p.x ?? 0) - 725) < 25, abs((p.y ?? 0) - 500) < 25 else {
        throw VisionFailure("移动目标验证失败")
      }
      await sink.click(at: p.targetScreenPoint(screenSize: size)!)
      precondition(
        clicks.count == 2 && abs(clicks.last!.x - 290) < 10 && abs(clicks.last!.y - 200) < 10)
      print("PASS real gateway to isolated mouse event", clicks.last!)
    }
  }
}
