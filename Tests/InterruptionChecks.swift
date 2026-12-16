import Foundation
import CoreGraphics

@main
struct InterruptionChecks {
    @MainActor static func main() async {
        let endpoint = RealtimeEndpoint.url(base: "https://realtime.example.org/v1/?route=a%2Fb", model: "demo")
        precondition(endpoint?.absoluteString == "wss://realtime.example.org/v1/realtime?route=a%2Fb&model=demo")
        let explicit = "wss://example.org/v1/speech?model=old"
        precondition(RealtimeEndpoint.url(base: explicit, model: "new")?.absoluteString == explicit)
        precondition(RealtimeEndpoint.url(base: "bad", model: "") == nil)
        print("PASS: WebSocket path, existing query, explicit model and invalid endpoint")
        let queue = LiveActionQueue()
        var events: [CGEventType] = []
        var stopAt = 1
        let input = InputController { event in
            precondition(event.getIntegerValueField(.eventSourceUserData) == InputController.eventTag)
            events.append(event.type)
            if events.count == stopAt { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let pt = CGPoint(x: 10, y: 20)
        func check(_ expected: [CGEventType]) {
            precondition(events == expected, "Unexpected events: \(events)")
            events.removeAll()
        }
        await queue.enqueue { await input.click(at: pt) }.value
        check([.mouseMoved])
        await queue.enqueue { await input.typeText("abcd") }.value
        check([.keyDown, .keyUp])
        await queue.enqueue { await input.pressHotkey(["cmd", "a"]) }.value
        check([.keyDown, .keyUp])
        stopAt = 2
        await queue.enqueue { await input.doubleClick(at: pt) }.value
        check([.mouseMoved, .leftMouseDown, .leftMouseUp])
        stopAt = 3
        await queue.enqueue { await input.drag(from: pt, to: .zero) }.value
        check([.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp])
        var order: [Int] = []
        queue.enqueue {
            order.append(1)
            await Task.yield()
            order.append(2)
        }
        await queue.enqueue { order.append(3) }.value
        precondition(order == [1,2,3])
        queue.enqueue {
            order.append(4)
            queue.cancelAll()
            precondition(Task.isCancelled)
        }
        await queue.enqueue { order.append(5) }.value
        await queue.enqueue { order.append(6) }.value
        precondition(order == [1,2,3,4,6])
        print("PASS: click, typing, hotkey, double click, drag, serialization, cancellation and restart")
    }
}
