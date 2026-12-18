import AppKit
import ApplicationServices

/// Bind one directional task to its original app and, when exposed by AX, window.
@MainActor
struct ArrowTarget {
  private let app: NSRunningApplication
  private let window: AXUIElement?
  private let input: InputController
  var name: String { app.localizedName ?? "目标应用" }

  private static func focusedWindow(_ pid: pid_t) -> AXUIElement? {
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.1)
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value)
        == .success,
      let value, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  init() throws {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid()
    else {
      throw VisionFailure("没有找到方向键目标，请先切到游戏窗口")
    }
    self.app = app
    let pid = app.processIdentifier
    window = Self.focusedWindow(pid)
    input = InputController { $0.postToPid(pid) }
  }

  func check() throws {
    try Task.checkCancellation()
    guard !app.isTerminated,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    else {
      throw VisionFailure("前台应用已改变，停止向\(name)发送方向键")
    }
    if let window {
      guard let current = Self.focusedWindow(app.processIdentifier), CFEqual(current, window) else {
        throw VisionFailure("\(name) 的活动窗口已改变，已停止发送方向键")
      }
    }
  }

  func send(_ keys: [String]) async throws -> Double {
    try check()
    let sent = LiveFramePump.now
    await input.pressHotkey(keys)
    try Task.checkCancellation()
    return sent
  }
}
