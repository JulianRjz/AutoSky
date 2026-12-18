import Foundation
import AppKit

/// The only result that the Pi conversation layer receives from the desktop
/// controller. In particular, a request for clarification is not completion.
struct DesktopToolOutcome: Codable, Sendable {
    enum Status: String, Codable, Sendable {
        case completed, blocked, cancelled
        case needsUser = "needs_user"
    }
    let status: Status
    let message: String
    let steps: Int
    let recentActions: [String]
}

struct PiHarnessEvent: Decodable {
    let type: String
    let turnID: String?
    let callID: String?
    let goal: String?
    let text: String?
    let ms: Int?
    let outcome: DesktopToolOutcome?
}

/// Long-lived Pi process, LF-delimited JSON over local pipes. Tool calls are
/// delivered to a single Swift consumer and tagged with the active turn ID.
/// The worker uses non-streaming HTTP for model completions.
@MainActor
final class PiHarnessClient {
    static let shared = PiHarnessClient()
    private init() {}

    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var received = Data()
    private var configuredBase = ""
    private var configuredKey = ""
    private var activeTurn: String?
    private var continuation: AsyncThrowingStream<PiHarnessEvent, Error>.Continuation?

    private func workerURL() throws -> URL {
        if let path = Bundle.main.resourceURL?.appendingPathComponent("pi-harness/worker.mjs"),
           FileManager.default.fileExists(atPath: path.path) { return path }
        // SwiftPM development runs from the project root.
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("harness/pi/worker.mjs")
        if FileManager.default.fileExists(atPath: local.path) { return local }
        throw VisionFailure("Pi Harness 资源缺失，请重新安装 AutoSky")
    }

    private func nodeURL() throws -> URL {
        let candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node",
                          "/usr/bin/node", NSHomeDirectory() + "/.local/bin/node"]
        if let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        throw VisionFailure("Pi Harness 需要 Node.js 22 或更新版本")
    }

    private func start(base: String, key: String) throws {
        if let process, process.isRunning, configuredBase == base, configuredKey == key { return }
        shutdown()
        let worker = try workerURL()
        let launch = Process()
        launch.executableURL = try nodeURL()
        launch.arguments = [worker.path]
        launch.currentDirectoryURL = worker.deletingLastPathComponent()
        let toWorker = Pipe()
        let fromWorker = Pipe()
        launch.standardInput = toWorker
        launch.standardOutput = fromWorker
        // Gateway secrets and provider diagnostics are never written to a log.
        launch.standardError = FileHandle.nullDevice
        let reader = fromWorker.fileHandleForReading
        reader.readabilityHandler = { [weak self, weak launch] handle in
            let data = handle.availableData
            DispatchQueue.main.async {
                guard let self, let launch, self.process === launch else { return }
                if !data.isEmpty { self.consume(data) }
            }
        }
        launch.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async {
                guard let self, self.process === ended else { return }
                self.output?.readabilityHandler = nil
                self.output = nil
                self.input = nil
                self.process = nil
                self.fail(VisionFailure("Pi Harness 进程已退出"))
            }
        }
        do {
            try launch.run()
        } catch {
            reader.readabilityHandler = nil
            throw VisionFailure("Pi Harness 启动失败：\(error.localizedDescription)")
        }
        process = launch
        input = toWorker.fileHandleForWriting
        output = reader
        received.removeAll()
        configuredBase = base
        configuredKey = key
        // The API key goes through a private stdin pipe rather than command-line
        // arguments, on-disk configuration, or child process environment.
        do {
            try send(["type": "configure", "baseURL": base, "apiKey": key])
        } catch {
            shutdown()
            throw error
        }
    }

    func begin(turnID: String, text: String, base: String, key: String) throws
        -> AsyncThrowingStream<PiHarnessEvent, Error> {
        if let activeTurn { cancel(turnID: activeTurn) }
        try start(base: base, key: key)
        let stream = AsyncThrowingStream<PiHarnessEvent, Error>.makeStream()
        activeTurn = turnID
        continuation = stream.continuation
        do {
            try send(["type": "prompt", "turnID": turnID, "text": text])
        } catch {
            fail(error)
            throw error
        }
        return stream.stream
    }

    func returnToolResult(turnID: String, callID: String, outcome: DesktopToolOutcome) throws {
        guard activeTurn == turnID else { return }
        let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(outcome))
        try send(["type": "tool_result", "turnID": turnID, "callID": callID, "outcome": result])
    }

    func cancel(turnID: String) {
        guard activeTurn == turnID else { return }
        try? send(["type": "abort", "turnID": turnID])
        continuation?.finish()
        continuation = nil
        activeTurn = nil
    }

    func resetConversation() {
        guard process?.isRunning == true else { return }
        try? send(["type": "reset"])
    }

    func shutdown() {
        if let activeTurn { cancel(turnID: activeTurn) }
        if process?.isRunning == true {
            try? send(["type": "shutdown"])
            process?.terminate()
        }
        output?.readabilityHandler = nil
        input = nil
        output = nil
        process = nil
        configuredBase = ""
        configuredKey = ""
        received.removeAll()
    }

    private func send(_ value: [String: Any]) throws {
        guard let input, process?.isRunning == true else {
            throw VisionFailure("Pi Harness 未连接")
        }
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(0x0A)
        do { try input.write(contentsOf: data) }
        catch { throw VisionFailure("Pi Harness 通信失败") }
    }

    private func consume(_ data: Data) {
        received.append(data)
        while let end = received.firstIndex(of: 0x0A) {
            let line = Data(received[..<end])
            received.removeSubrange(...end)
            guard !line.isEmpty else { continue }
            guard let event = try? JSONDecoder().decode(PiHarnessEvent.self, from: line) else {
                fail(VisionFailure("Pi Harness 返回无法识别的事件"))
                shutdown()
                return
            }
            if event.type == "process_error" {
                fail(VisionFailure(event.text ?? "Pi Harness 初始化失败"))
                shutdown()
                return
            }
            guard let turnID = event.turnID, turnID == activeTurn else { continue }
            continuation?.yield(event)
            if ["complete", "cancelled", "error"].contains(event.type) {
                continuation?.finish()
                continuation = nil
                activeTurn = nil
            }
        }
    }

    private func fail(_ error: Error) {
        continuation?.finish(throwing: error)
        continuation = nil
        activeTurn = nil
    }
}
