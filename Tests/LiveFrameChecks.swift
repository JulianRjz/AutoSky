import Foundation

@main
struct LiveFrameChecks {
    @MainActor static func main() async throws {
        precondition(RealtimePlan.parse(#"{"action":"wait"}"#)?.actions.count == 1)
        precondition(RealtimePlan.parse("[]") == nil)
        precondition(RealtimePlan.parse("not json") == nil)
        let deadline = PlanningDeadline()
        var ticks: [Int] = []
        deadline.start(maxSeconds: 10, tick: 1_000_000) { ticks.append($0) }
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(ticks == Array(1...10))
        deadline.start(tick: 1_000_000) { _ in fatalError("cancelled deadline") }
        deadline.cancel()
        print("PASS: Realtime plan decoding, deadline and cancellation")
        let q = DispatchQueue(label: "autosky.test")
        let pump = LiveFramePump(queue: q, interval: 0.05)
        pump.reset(active: true)
        let success: LiveFramePump.Writer = { _, finish in finish(true) }
        pump.offer(.init(captured: 1, jpeg: "A"), write: success)
        let first = await pump.wait(after: 0, timeout: 1)
        precondition(first?.sequence == 1)
        let old = await pump.wait(after: 1, timeout: 0.02)
        precondition(old == nil)
        pump.rejectLast(backoff: 0.09)
        let start = LiveFramePump.now
        for i in [2, 4, 3] {
            pump.offer(.init(captured: Double(i), jpeg: "B"), write: success)
        }
        let latest = await pump.wait(after: 1, timeout: 1)
        precondition(latest?.sequence == 2 && latest?.captured == 4 && latest!.sent - start > 0.08)
        pump.offer(.init(captured: 5, jpeg: "failed")) { _, finish in finish(false) }
        let failed = await pump.wait(after: 4, timeout: 0.12)
        precondition(failed == nil)
        let cancelled = Task { await pump.wait(after: 4, timeout: 2) }
        cancelled.cancel()
        let cancelResult = await cancelled.value
        precondition(cancelResult == nil)
        pump.reset(active: true)
        await withCheckedContinuation { started in
            pump.offer(.init(captured: 6, jpeg: "old")) { _, finish in
                started.resume()
                q.asyncAfter(deadline: .now() + 0.03) { finish(true) }
            }
        }
        pump.reset(active: false)
        pump.reset(active: true)
        let late = await pump.wait(after: 0, timeout: 0.08)
        precondition(late == nil)
        print("PASS: freshness, backoff, replacement, failure, cancellation, reconnect")
        let client = OmniRealtimeStreamClient()
        let ready = DispatchSemaphore(value: 0)
        client.onSessionReady = { ready.signal() }
        client.onError = { print("Socket error:", $0) }
        let received = DispatchSemaphore(value: 0)
        var count = 0
        client.onTextCompleted = { text in
            let actions = RealtimePlan.parse(text)!.actions
            count += 1
            if count == 1 {
                precondition(actions.map(\.action) == [.click, .wait])
                precondition(actions[0].x == 234 && actions[0].y == 290 && actions[1].duration == 1.5)
            } else { precondition(actions.first?.action == .done) }
            received.signal()
        }
        let port = Int(CommandLine.arguments[1])!
        try client.connect(wsBaseURL: "ws://127.0.0.1:\(port)/realtime", apiKey: "", model: "test")
        precondition(ready.wait(timeout: .now() + 4) == .success)
        let t = LiveFramePump.now
        client.sendVideoFrame(base64JPEG: "A", captured: t)
        let a = await client.liveFrames.wait(after: t-1, timeout: 1)
        precondition(a != nil)
        client.sendVideoFrame(base64JPEG: "B", captured: LiveFramePump.now)
        try await Task.sleep(nanoseconds: 50_000_000)
        let cutoff = LiveFramePump.now
        client.sendVideoFrame(base64JPEG: "C", captured: cutoff + 0.000001)
        let c = await client.liveFrames.wait(after: cutoff, timeout: 2)
        precondition(c?.sequence == 2)
        client.requestTurn("test")
        precondition(received.wait(timeout: .now() + 3) == .success)
        let after = LiveFramePump.now
        client.sendVideoFrame(base64JPEG: "D", captured: after)
        let fresh = await client.liveFrames.wait(after: after - 0.000001, timeout: 2)
        precondition(fresh?.sequence == 3)
        client.requestTurn("verify")
        precondition(received.wait(timeout: .now() + 3) == .success)
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(count == 2)
        client.disconnect()
        try await Task.sleep(nanoseconds: 200_000_000)
        let speech = OmniRealtimeStreamClient()
        let voiceResult = DispatchSemaphore(value: 0)
        speech.onTextCompleted = { text in
            precondition(RealtimePlan.parse(text)?.actions.first?.action == .wait)
            voiceResult.signal()
        }
        try speech.connect(wsBaseURL: "ws://127.0.0.1:\(port)/realtime", apiKey: "", model: "test", voice: true)
        precondition(voiceResult.wait(timeout: .now() + 3) == .success)
        speech.disconnect()
        try await Task.sleep(nanoseconds: 200_000_000)
    }
}
