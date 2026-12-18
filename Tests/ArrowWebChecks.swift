import AppKit
import WebKit

// Local keyboard receiver: no desktop screenshot, user browser or external URL.
@main
struct ArrowWebChecks {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let rect = NSRect(x: 0, y: 0, width: 390, height: 160)
    let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
    window.title = "AutoSky · 方向键测试"
    let web = WKWebView(frame: rect)
    window.contentView = web
    window.center()
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    web.loadHTMLString(
      """
      <body tabindex="0">AutoSky keyboard test
      <script>
      window.keys = [];
      document.addEventListener('keydown',e=>{
        e.preventDefault(); keys.push(e.key); document.body.textContent=keys.join(' ');
      });
      </script>
      """, baseURL: nil)
    Task { @MainActor in
      do {
        for _ in 0..<60 {
          try await Task.sleep(nanoseconds: 100_000_000)
          if !web.isLoading && window.isKeyWindow { break }
        }
        window.makeFirstResponder(web)
        _ = try await web.evaluateJavaScript("document.body.focus(); true")
        let pid = getpid()
        let controller = InputController { $0.postToPid(pid) }
        for direction in ["Down", "左方向键", "↑", "右方向键"] {
          guard window.isKeyWindow else {
            print("test window lost focus")
            exit(2)
          }
          await controller.pressHotkey([direction])
          try await Task.sleep(nanoseconds: 120_000_000)
        }
        let keys = try await web.evaluateJavaScript("window.keys.join(',')") as? String
        print("WebKit received", keys ?? "nil")
        exit(keys == "ArrowDown,ArrowLeft,ArrowUp,ArrowRight" ? 0 : 1)
      } catch {
        print(error)
        exit(2)
      }
    }
    app.run()
  }
}
