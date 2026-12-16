import Foundation

/// One frame in flight and one replaceable pending frame. The transport callback
/// confirms a local WebSocket write only, never inference or server acceptance.
final class LiveFramePump {
    struct Frame {
        let captured: TimeInterval
        let jpeg: String
    }
    struct Receipt {
        let captured: TimeInterval
        let sent: TimeInterval
        let sequence: Int
    }
    typealias Writer = (Frame, @escaping (Bool) -> Void) -> Void
    private let queue: DispatchQueue
    private let interval: TimeInterval
    private let lock = NSLock()
    private var generation = 0
    private var active = false
    private var pending: Frame?
    private var scheduled = false
    private var nextAllowed: TimeInterval = 0
    private var latestCapture: TimeInterval = 0
    private var sequence = 0
    private var receipt: Receipt?

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(queue: DispatchQueue, interval: TimeInterval = 1.05) {
        self.queue = queue
        self.interval = interval
    }

    func reset(active: Bool) {
        lock.withLock {
            generation += 1
            self.active = active
            pending = nil
            receipt = nil
            scheduled = false
            nextAllowed = 0
            rejection = 0
            latestCapture = 0
            sequence = 0
        }
    }

    func rejectLast(backoff: TimeInterval) {
        lock.withLock {
            receipt = nil
            rejection += 1
            nextAllowed = max(nextAllowed, Self.now + backoff)
        }
    }

    func offer(_ frame: Frame, write: @escaping Writer) {
        lock.withLock {
            guard active, frame.captured > latestCapture else { return }
            latestCapture = frame.captured
            pending = frame
            if !scheduled { schedule(write) }
        }
    }

    // Caller holds lock. Recheck cooldown on wake in case the server requested backoff.
    private func schedule(_ write: @escaping Writer) {
        scheduled = true
        let token = generation
        queue.asyncAfter(deadline: .now() + max(0, nextAllowed - Self.now)) { [weak self] in
            guard let self else { return }
            let next: (Frame, Int)? = self.lock.withLock {
                guard self.active, self.generation == token else { return nil }
                guard Self.now >= self.nextAllowed else {
                    self.schedule(write)
                    return nil
                }
                defer { self.pending = nil }
                self.nextAllowed = Self.now + self.interval
                return self.pending.map { ($0, self.rejection) }
            }
            guard let (frame, revision) = next else { return }
            let captured = frame.captured
            write(frame) { [weak self] success in
                guard let self else { return }
                self.lock.withLock {
                    guard self.active, self.generation == token else { return }
                    if success && revision == self.rejection {
                        self.sequence += 1
                        self.receipt = Receipt(captured: captured, sent: Self.now, sequence: self.sequence)
                    }
                    self.scheduled = false
                    if self.pending != nil { self.schedule(write) }
                }
            }
        }
    }

    private var rejection = 0

    func wait(after cutoff: TimeInterval, timeout: TimeInterval) async -> Receipt? {
        let token = lock.withLock { generation }
        let deadline = Self.now + timeout
        while !Task.isCancelled && Self.now < deadline {
            let state = lock.withLock { (active && generation == token, receipt) }
            guard state.0 else { return nil }
            if let value = state.1, value.captured > cutoff { return value }
            do { try await Task.sleep(nanoseconds: 10_000_000) }
            catch { return nil }
        }
        return nil
    }
}
