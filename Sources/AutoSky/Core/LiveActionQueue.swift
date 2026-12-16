// Each live callback is independent of the socket startup task. Keep a
// cancellation handle for every batch, including ones waiting on earlier work.
@MainActor
final class LiveActionQueue {
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var sequence = 0

    @discardableResult
    func enqueue(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = tasks[sequence]
        sequence += 1
        let id = sequence
        let task = Task { @MainActor [weak self] in
            defer { self?.tasks[id] = nil }
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
        tasks[id] = task
        return task
    }

    func cancelAll() {
        // Preserve ordering until held buttons and keys have been released.
        for task in tasks.values { task.cancel() }
    }
}
