import AppKit
import WebKit

// Fixed visual fixtures, not a game. Only synthetic frames reach the gateway.
// WebKit timestamps events delivered to a private local page, not a user browser.
@main
struct ControlBench {
  static let goal = "玩这个2048游戏，上下左右来操作"
  static let fixtures = [
    [2, 2, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    [4, 0, 0, 0, 4, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0],
    [8, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0],
    [8, 2, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 2],
    [8, 2, 0, 2, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0],
    [8, 4, 0, 0, 2, 0, 0, 0, 0, 2, 0, 0, 2, 0, 0, 0],
  ]
  static func fixture(_ cells: [Int], side: Int = 60, modern: Bool = false) -> TrackingFrame {
    let palette: [Int: UInt32] =
      modern
      ? [
        0: 0xffba_ad99, 2: 0xffec_e4db, 4: 0xffe8_d9ba, 8: 0xffea_b37e, 16: 0xffe9_9568, 32: 0xffe8_7f64,
      ]
      : [
        0: 0xffcd_c1b4, 2: 0xffee_e4da, 4: 0xffed_e0c8, 8: 0xfff2_b179, 16: 0xfff5_9563,
      ]
    let digits = [
      2: ["111", "001", "111", "100", "111"], 4: ["101", "101", "111", "001", "001"],
      8: ["111", "101", "111", "101", "111"],
    ]
    var pixels = [UInt32](repeating: 0xfffa_f8ef, count: 1024 * 664)
    let gap = modern ? side / 11 : side / 8
    for y in 0..<(4 * (side + gap) + gap) {
      for x in 0..<(4 * (side + gap) + gap) {
        let i = x / (side + gap)
        let j = y / (side + gap)
        let u = x % (side + gap) - gap
        let v = y % (side + gap) - gap
        var c: UInt32 = modern ? 0xff99_8b7c : 0xffbb_ada0
        if u >= 0 && v >= 0 {
          let n = cells[4 * j + i]
          c = palette[n]!
          let k = side / 10
          let a = u - side / 2 + 3 * k / 2
          let b = v - side / 2 + 5 * k / 2
          if let d = digits[n], a >= 0, b >= 0, a < 3 * k, b < 5 * k, Array(d[b / k])[a / k] == "1"
          {
            c = 0xff55_4d44
          }
        }
        pixels[(y + 137) * 1024 + x + 302] = c
      }
    }
    return TrackingFrame(
      time: LiveFramePump.now, width: 1024, height: 664, stride: 4096,
      pixels: pixels.withUnsafeBytes { Data($0) })
  }
  @MainActor static func snapshot(_ web: WKWebView) async throws -> TrackingFrame {
    let image = try await web.takeSnapshot(configuration: nil)
    let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    var pixels = Data(count: 1024 * 664 * 4)
    pixels.withUnsafeMutableBytes { buf in
      let ctx = CGContext(
        data: buf.baseAddress, width: 1024, height: 664, bitsPerComponent: 8, bytesPerRow: 4096,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.premultipliedFirst.rawValue)!
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1024, height: 664))
    }
    return TrackingFrame(
      time: LiveFramePump.now, width: 1024, height: 664, stride: 4096, pixels: pixels)
  }
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let rect = NSRect(x: 0, y: 0, width: 768, height: 498)
    let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "AutoSky · 按键延迟测试"
    let web = WKWebView(frame: rect)
    window.contentView = web
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    let mode = CommandLine.arguments.last!
    let replay = mode == "replay"
    var states = fixtures
    if replay {
      // Pre-render an input trace with a known spawn after every move. The app
      // only receives pixels, not the expected state or the spawn schedule.
      states = Array(fixtures.prefix(3))
      for spawn in [12, 9, 15] {
        let board = TilePolicy.read(fixture(states.last!))!
        let key = TilePolicy.choose(board)!.keys!.first!
        var next = TilePolicy.projected(
          board.cells, ["left", "up", "right", "down"].firstIndex(of: key)!)!
        next[next[spawn] == 0 ? spawn : next.lastIndex(of: 0)!] = 1
        states.append(next.map { $0 == 0 ? 0 : 1 << $0 })
      }
    }
    let screens = states.map { (try! fixture($0).jpeg()).base64EncodedString() }
    web.loadHTMLString(
      """
      <body style="margin:0" tabindex=0><img width=768 id=screenImage><script>
      const images=\(screens).map(data=>"data:image/jpeg;base64,"+data);
      screenImage.src=images[0];
      window.keys=[];document.addEventListener('keydown',e=>{e.preventDefault();keys.push([e.key,performance.now()]);setTimeout(()=>{if(keys.length<images.length)screenImage.src=images[keys.length]},120);});
      </script>
      """, baseURL: nil)
    Task { @MainActor in
      do {
        for _ in 0..<60 {
          try await Task.sleep(nanoseconds: 100_000_000)
          if !web.isLoading && window.isKeyWindow { break }
        }
        window.makeFirstResponder(web)
        _ = try await web.evaluateJavaScript("document.body.focus();true")
        let input = InputController { $0.postToPid(getpid()) }
        let rules = TaskRules(goal)
        let cfg = UserDefaults(suiteName: "com.autosky.macos")!
        let client = try DeepSeekVision(
          base: cfg.string(forKey: "autosky.baseURL")!, key: cfg.string(forKey: "autosky.apiKey")!)
        var lastMove: TilePolicy.Move?
        precondition(TilePolicy.enabled(goal: goal, rules: rules))
        precondition(!TilePolicy.enabled(goal: goal + "到500分停止", rules: rules))
        for side in [34, 48, 60, 89, 105] {
          let board = TilePolicy.read(fixture(states[0], side: side))
          precondition(board?.cells == [1, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        }
        let actual = [2, 0, 0, 0, 32, 0, 0, 0, 16, 0, 2, 2, 2, 16, 2, 8]
        let modern = TilePolicy.read(fixture(actual, side: 52, modern: true))
        precondition(modern?.cells == [1, 0, 0, 0, 5, 0, 0, 0, 4, 0, 1, 1, 1, 4, 1, 3])
        let a = TilePolicy.read(fixture(states[0]))!
        let b = TilePolicy.read(fixture(states[1]))!
        precondition(TilePolicy.follows(a, key: "left", new: b))
        precondition(!TilePolicy.follows(a, key: "right", new: b))
        precondition(TilePolicy.read(fixture([Int](repeating: 0, count: 16))) == nil)
        print("PASS 5 scales, goal gating, observed spawn and mismatch rejection")
        var prior: TrackingFrame?
        var history = [String]()
        var feedback = ActionFeedback()
        for state in states {
          var frame = fixture(state)
          if mode == "web" || replay {
            let deadline = LiveFramePump.now + 1
            repeat {
              frame = try await snapshot(web)
              if let board = TilePolicy.read(frame), board != prior.flatMap({ TilePolicy.read($0) }) {
                if !replay || lastMove == nil
                  || TilePolicy.follows(
                    lastMove!.board, key: lastMove!.decision.keys![0], new: board)
                {
                  break
                }
              }
              try await Task.sleep(nanoseconds: 10_000_000)
            } while LiveFramePump.now < deadline
            guard let visible = TilePolicy.read(frame),
              visible.cells == TilePolicy.read(fixture(state))?.cells
            else {
              print("invalid visual read")
              exit(3)
            }
          }
          let obs = feedback.observation(frame, compact: mode == "compact")
          let start = LiveFramePump.now
          let prompt = "用户任务：\(goal)\n近期动作：\(history.joined(separator:" → "))\n控件参考：" + obs.note
          let action: AgentDecision
          if mode == "local" || mode == "web" || replay {
            guard let move = await TilePolicy.move(frame: frame, previous: replay ? lastMove : nil)
            else {
              print("no match")
              exit(2)
            }
            lastMove = move
            action = move.decision
            precondition(
              TilePolicy.projected(
                state, ["left", "up", "right", "down"].firstIndex(of: action.keys!.first!)!) != nil)
          } else {
            action = try await client.decide(
              frame, prompt: prompt, rules: rules, before: prior, compact: mode == "compact")
          }
          let decided = LiveFramePump.now
          guard window.isKeyWindow, let keys = action.keys, rules.permits(action) else {
            print("blocked", action.shortSummary)
            exit(2)
          }
          await input.pressHotkey(keys)
          feedback.dispatched(action, before: frame)
          history.append(action.shortSummary)
          prior = frame
          print("decision ms", Int(1000 * (decided - start)), keys)
          if mode == "baseline" { try await Task.sleep(nanoseconds: 180_000_000) }
        }
        let times = try await web.evaluateJavaScript("keys.map(x=>Math.round(x[1]))") as! [Int]
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        print(
          "received", times.count, "gaps ms", gaps, "mean", gaps.reduce(0, +) / max(1, gaps.count))
        exit(times.count == states.count ? 0 : 1)
      } catch {
        print(error)
        exit(2)
      }
    }
    app.run()
  }
}
