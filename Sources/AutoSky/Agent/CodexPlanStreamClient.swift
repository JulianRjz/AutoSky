import Foundation

enum CodexPlanError: LocalizedError {
    case cliNotFound
    case notSignedIn(String)
    case lockdownFailed(String)
    case processError(String)
    case rpcError(String)
    case timeout(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "未检测到本机 Codex CLI。请先安装 Codex CLI（如 brew install codex）并执行 `codex login` 登录 ChatGPT 订阅。"
        case .notSignedIn(let hint):
            return "Codex CLI 尚未登录 ChatGPT 订阅。\(hint)"
        case .lockdownFailed(let reason):
            return "Codex CLI 安全锁定失败：\(reason)"
        case .processError(let msg):
            return "Codex 进程异常：\(msg)"
        case .rpcError(let msg):
            return "Codex 协议错误：\(msg)"
        case .timeout(let stage):
            return "Codex \(stage) 响应超时。"
        case .emptyResponse:
            return "Codex 未返回有效动作内容。"
        }
    }
}

enum CodexLoginStatus: Equatable {
    case unchecked
    case checking
    case chatgpt(String)
    case apiKey(String)
    case signedOut
    case missing
    case unknown

    var isUsable: Bool {
        if case .chatgpt = self { return true }
        return false
    }

    var summary: String {
        switch self {
        case .unchecked: return "尚未检测本机 Codex CLI"
        case .checking: return "正在检测本机 Codex CLI 登录状态..."
        case .chatgpt(let path): return "已登录 ChatGPT 订阅（\(path)）"
        case .apiKey(let path): return "Codex 当前仅使用 API Key 登录（\(path)），请运行 codex login 切换 ChatGPT 订阅"
        case .signedOut: return "已找到 Codex CLI，但未登录；请在终端运行 codex login 选择 Sign in with ChatGPT"
        case .missing: return "未找到 codex CLI，请先安装并运行 codex login"
        case .unknown: return "无法确认 Codex 登录状态，请点击重新检测"
        }
    }
}

/// Native Swift client for OpenAI's ChatGPT subscription via the user's local `codex app-server`
/// (inspired by Freefall's `chatgpt:` provider). Zero API key required: reuses `codex login`
/// credentials, keeps a warm locked-down app-server subprocess, and streams `item/agentMessage/delta`
/// incrementally into AutoSky's `ResponsesActionExtractor`.
final class CodexPlanStreamClient: @unchecked Sendable {
    static let shared = CodexPlanStreamClient()

    private static let disableFeatures: [String] = [
        "shell_tool",
        "unified_exec",
        "apps",
        "plugins",
        "browser_use",
        "browser_use_external",
        "computer_use",
        "in_app_browser",
        "image_generation",
        "view_image",
        "multi_agent",
        "multi_agent_v2",
        "memories",
        "hooks",
        "goals",
        "sleep_tool",
        "tool_suggest",
        "web_search_request",
        "web_search_cached",
        "standalone_web_search",
        "skill_mcp_dependency_install",
        "request_permissions_tool",
    ]

    private static let allowedItems: Set<String> = [
        "userMessage", "agentMessage", "reasoning", "plan", "contextCompaction"
    ]

    private static let envKeep: Set<String> = [
        "HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SHELL",
        "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "CODEX_HOME",
        "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY",
        "https_proxy", "http_proxy", "no_proxy", "all_proxy",
        "__CF_USER_TEXT_ENCODING"
    ]

    private let ioQueue = DispatchQueue(label: "com.autosky.codex.io")
    private let stateLock = NSLock()

    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var stdoutBuffer = Data()
    private var stderrLines: [String] = []
    private var nextRequestId: Int = 1
    private var pendingRequests: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var threadHandlers: [String: ([String: Any]) -> Void] = [:]
    private var isInitialized = false
    private var cachedLaunchArgs: [String]? = nil
    private var cachedCodexPath: String? = nil

    private init() {}

    // MARK: - Discovery & Login Status

    static func findCodexBinary() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var dirs = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.cargo/bin",
        ]
        if let nvmVersions = try? fm.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node") {
            for v in nvmVersions.sorted(by: >) {
                dirs.append("\(home)/.nvm/versions/node/\(v)/bin")
            }
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":").map(String.init) where dir.hasPrefix("/") {
                if !dirs.contains(dir) { dirs.append(dir) }
            }
        }
        for dir in dirs {
            let candidate = "\(dir)/codex"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func trimmedEnvironment(forCodex codexPath: String) -> [String: String] {
        let env = ProcessInfo.processInfo.environment
        var out: [String: String] = [:]
        for (k, v) in env where envKeep.contains(k) || k.hasPrefix("LC_") {
            out[k] = v
        }
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var pathDirs: [String] = [
            (codexPath as NSString).deletingLastPathComponent,
            ((URL(fileURLWithPath: codexPath).resolvingSymlinksInPath().path) as NSString).deletingLastPathComponent,
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        if let nvmVersions = try? fm.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node") {
            for v in nvmVersions.sorted(by: >) {
                pathDirs.append("\(home)/.nvm/versions/node/\(v)/bin")
            }
        }
        var unique: [String] = []
        for d in pathDirs where !d.isEmpty && fm.fileExists(atPath: d) && !unique.contains(d) {
            unique.append(d)
        }
        out["PATH"] = unique.joined(separator: ":")
        return out
    }

    static func checkLoginStatus() async -> CodexLoginStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let codex = findCodexBinary() else {
                    continuation.resume(returning: .missing)
                    return
                }
                guard let (code, output) = runSync(executable: codex, arguments: ["login", "status"], timeout: 10) else {
                    continuation.resume(returning: .unknown)
                    return
                }
                let lower = output.lowercased()
                if code != 0 || lower.contains("not logged in") {
                    continuation.resume(returning: .signedOut)
                } else if lower.contains("chatgpt") {
                    continuation.resume(returning: .chatgpt(codex))
                } else if lower.contains("api key") {
                    continuation.resume(returning: .apiKey(codex))
                } else {
                    continuation.resume(returning: .unknown)
                }
            }
        }
    }

    private static func runSync(executable: String, arguments: [String], timeout: TimeInterval = 15) -> (Int32, String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = trimmedEnvironment(forCodex: executable)
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if p.isRunning {
            p.terminate()
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        return (p.terminationStatus, text)
    }

    // MARK: - Lockdown & Persistent Server Lifecycle

    private func resolveLaunchArguments() throws -> (String, [String]) {
        if let path = cachedCodexPath, let args = cachedLaunchArgs {
            return (path, args)
        }
        guard let codex = Self.findCodexBinary() else {
            throw CodexPlanError.cliNotFound
        }
        guard let (fCode, fOut) = Self.runSync(executable: codex, arguments: ["features", "list"]),
              fCode == 0 else {
            throw CodexPlanError.lockdownFailed("无法读取 codex features list")
        }
        let available = Set(
            fOut.split(separator: "\n")
                .compactMap { $0.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) }
        )
        guard available.contains("shell_tool") else {
            throw CodexPlanError.lockdownFailed("当前 Codex CLI 不支持关闭 shell_tool，请先升级 Codex CLI")
        }
        var disableFlags: [String] = []
        for feat in Self.disableFeatures where available.contains(feat) {
            disableFlags.append("--disable")
            disableFlags.append(feat)
        }

        // Disable all user MCP servers so Codex cannot invoke external tools during desktop control
        var args = ["app-server"] + disableFlags + ["-c", "web_search=\"disabled\""]
        if let (mCode, mOut) = Self.runSync(executable: codex, arguments: disableFlags + ["mcp", "list", "--json"]),
           mCode == 0,
           let data = mOut.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let safeKey = try? NSRegularExpression(pattern: "^[A-Za-z0-9_-]+$")
            for item in list {
                if let name = item["name"] as? String, !name.isEmpty,
                   safeKey?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil {
                    args.append("-c")
                    args.append("mcp_servers.\(name).enabled=false")
                }
            }
        }
        cachedCodexPath = codex
        cachedLaunchArgs = args
        return (codex, args)
    }

    private func ensureServerRunning() async throws {
        let alreadyReady = stateLock.withLock {
            isInitialized && (process?.isRunning == true)
        }
        if alreadyReady { return }

        shutdown()

        let (codex, args) = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(String, [String]), Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    cont.resume(returning: try self.resolveLaunchArguments())
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }

        let workdir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AutoSky/codex-workdir")
        try? FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: codex)
        p.arguments = args
        p.environment = Self.trimmedEnvironment(forCodex: codex)
        p.currentDirectoryURL = workdir

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        stateLock.withLock {
            self.process = p
            self.stdinPipe = inPipe
            self.stdoutPipe = outPipe
            self.stderrPipe = errPipe
            self.stdoutBuffer = Data()
            self.stderrLines = []
            self.isInitialized = false
        }

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self.handleServerClosed()
                return
            }
            self.ioQueue.async {
                self.ingestStdoutChunk(chunk)
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: chunk, encoding: .utf8) {
                self.stateLock.withLock {
                    for line in text.split(separator: "\n") {
                        self.stderrLines.append(String(line))
                        if self.stderrLines.count > 20 { self.stderrLines.removeFirst() }
                    }
                }
            }
        }

        p.terminationHandler = { [weak self] _ in
            self?.handleServerClosed()
        }

        do {
            try p.run()
        } catch {
            shutdown()
            throw CodexPlanError.processError("无法启动 Codex CLI：\(error.localizedDescription)")
        }

        // JSON-RPC handshake
        do {
            _ = try await sendRPC(
                method: "initialize",
                params: [
                    "clientInfo": ["name": "autosky", "title": "AutoSky", "version": "1.0.0"],
                    "capabilities": ["experimentalApi": true]
                ],
                timeoutSeconds: 20
            )
            try sendNotification(method: "initialized", params: nil)
            let acct = try await sendRPC(method: "account/read", params: [:], timeoutSeconds: 15)
            guard let accountObj = acct["account"] as? [String: Any], !accountObj.isEmpty else {
                shutdown()
                throw CodexPlanError.notSignedIn("请在终端运行 `codex login` 并选择 Sign in with ChatGPT。")
            }
            stateLock.withLock { self.isInitialized = true }
        } catch {
            shutdown()
            throw error
        }
    }

    func shutdown() {
        let (proc, pending, handlers) = stateLock.withLock { () -> (Process?, [Int: CheckedContinuation<[String: Any], Error>], [String: ([String: Any]) -> Void]) in
            let p = self.process
            self.process = nil
            self.stdoutPipe?.fileHandleForReading.readabilityHandler = nil
            self.stderrPipe?.fileHandleForReading.readabilityHandler = nil
            try? self.stdinPipe?.fileHandleForWriting.close()
            self.stdinPipe = nil
            self.stdoutPipe = nil
            self.stderrPipe = nil
            self.stdoutBuffer = Data()
            self.isInitialized = false
            let pend = self.pendingRequests
            self.pendingRequests.removeAll()
            let hand = self.threadHandlers
            self.threadHandlers.removeAll()
            return (p, pend, hand)
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
        let err = CodexPlanError.processError("Codex 服务已关闭")
        for (_, cont) in pending {
            cont.resume(throwing: err)
        }
        for (_, h) in handlers {
            h(["_closed": true])
        }
    }

    private func handleServerClosed() {
        let (pending, handlers, tail) = stateLock.withLock { () -> ([Int: CheckedContinuation<[String: Any], Error>], [String: ([String: Any]) -> Void], String) in
            self.isInitialized = false
            let pend = self.pendingRequests
            self.pendingRequests.removeAll()
            let hand = self.threadHandlers
            self.threadHandlers.removeAll()
            let errTail = self.stderrLines.suffix(3).joined(separator: " | ")
            return (pend, hand, errTail)
        }
        let msg = tail.isEmpty ? "Codex CLI 进程已退出" : "Codex CLI 已退出：\(tail)"
        let err = CodexPlanError.processError(msg)
        for (_, cont) in pending {
            cont.resume(throwing: err)
        }
        for (_, h) in handlers {
            h(["_closed": true, "_error": msg])
        }
    }

    private func ingestStdoutChunk(_ chunk: Data) {
        var lines: [Data] = []
        stateLock.withLock {
            stdoutBuffer.append(chunk)
            while let nlIndex = stdoutBuffer.firstIndex(of: 0x0A) {
                let lineData = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<nlIndex)
                stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...nlIndex)
                if !lineData.isEmpty {
                    lines.append(lineData)
                }
            }
        }
        for lineData in lines {
            guard let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }
            dispatchMessage(json)
        }
    }

    private func dispatchMessage(_ msg: [String: Any]) {
        if let method = msg["method"] as? String {
            let params = msg["params"] as? [String: Any]
            let tid = params?["threadId"] as? String
            if let tid, let handler = stateLock.withLock({ threadHandlers[tid] }) {
                handler(msg)
                return
            }
            // Server-initiated request for an unknown/untracked thread: fail closed immediately
            if let reqId = msg["id"] {
                if method.contains("Approval") || method.contains("requestApproval") {
                    let decision: [String: Any] = method.contains("/") ? ["decision": "cancel"] : ["decision": "abort"]
                    try? sendRawJSON(["id": reqId, "result": decision])
                } else {
                    try? sendRawJSON(["id": reqId, "error": ["code": -32601, "message": "not supported by AutoSky"]])
                }
            }
            return
        }

        if let id = msg["id"] as? Int {
            let cont = stateLock.withLock { pendingRequests.removeValue(forKey: id) }
            guard let cont else { return }
            if let err = msg["error"] as? [String: Any] {
                let errMsg = (err["message"] as? String) ?? "unknown rpc error"
                cont.resume(throwing: CodexPlanError.rpcError(String(errMsg.prefix(220))))
            } else {
                let result = (msg["result"] as? [String: Any]) ?? [:]
                cont.resume(returning: result)
            }
        }
    }

    private func sendRawJSON(_ dict: [String: Any]) throws {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else {
            throw CodexPlanError.rpcError("JSON 序列化失败")
        }
        var packet = data
        packet.append(0x0A)
        let handle = stateLock.withLock { stdinPipe?.fileHandleForWriting }
        guard let handle else {
            throw CodexPlanError.processError("Codex stdin 不可用")
        }
        do {
            try handle.write(contentsOf: packet)
        } catch {
            throw CodexPlanError.processError("写入 Codex 管道失败：\(error.localizedDescription)")
        }
    }

    private func sendNotification(method: String, params: [String: Any]?) throws {
        var body: [String: Any] = ["method": method]
        if let params { body["params"] = params }
        try sendRawJSON(body)
    }

    private func sendRPC(method: String, params: [String: Any], timeoutSeconds: TimeInterval = 30) async throws -> [String: Any] {
        let reqId: Int = stateLock.withLock {
            let id = nextRequestId
            nextRequestId += 1
            return id
        }
        return try await withCheckedThrowingContinuation { cont in
            stateLock.withLock {
                pendingRequests[reqId] = cont
            }
            let body: [String: Any] = ["method": method, "id": reqId, "params": params]
            do {
                try sendRawJSON(body)
            } catch {
                let removed = stateLock.withLock { pendingRequests.removeValue(forKey: reqId) }
                removed?.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                guard let self else { return }
                let timedOut = self.stateLock.withLock { self.pendingRequests.removeValue(forKey: reqId) }
                timedOut?.resume(throwing: CodexPlanError.timeout(method))
            }
        }
    }

    // MARK: - Public API (Aligned with ResponsesStreamClient)

    func testConnection(model: String, effort: String) async throws -> String {
        let t0 = Date()
        try await ensureServerRunning()

        var threadParams: [String: Any] = [
            "baseInstructions": "Reply with OK only.",
            "sandbox": "read-only",
            "approvalPolicy": "never",
            "ephemeral": true,
            "config": ["web_search": "disabled"],
            "serviceName": "autosky"
        ]
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            threadParams["model"] = trimmedModel
        }

        let started = try await sendRPC(method: "thread/start", params: threadParams, timeoutSeconds: 300)
        guard let thread = started["thread"] as? [String: Any],
              let threadId = thread["id"] as? String, !threadId.isEmpty else {
            throw CodexPlanError.rpcError("thread/start 未返回 thread id")
        }

        let (stream, continuation) = AsyncStream<[String: Any]>.makeStream()
        stateLock.withLock {
            threadHandlers[threadId] = { msg in continuation.yield(msg) }
        }
        defer {
            stateLock.withLock { _ = threadHandlers.removeValue(forKey: threadId) }
            continuation.finish()
        }

        var turnParams: [String: Any] = [
            "threadId": threadId,
            "input": [["type": "text", "text": "Reply OK only.", "text_elements": []]]
        ]
        let trimmedEffort = effort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEffort.isEmpty {
            turnParams["effort"] = trimmedEffort
        }

        _ = try await sendRPC(method: "turn/start", params: turnParams, timeoutSeconds: 20)

        var replyText = ""
        var ttftMs: Int? = nil
        for await msg in stream {
            if msg["_closed"] as? Bool == true {
                throw CodexPlanError.processError((msg["_error"] as? String) ?? "Codex 进程意外中断")
            }
            let method = (msg["method"] as? String) ?? ""
            let params = (msg["params"] as? [String: Any]) ?? [:]
            if method == "item/agentMessage/delta", let delta = params["delta"] as? String {
                if ttftMs == nil { ttftMs = Int(Date().timeIntervalSince(t0) * 1000) }
                replyText += delta
            } else if method == "error" && (params["willRetry"] as? Bool) != true {
                let errMsg = ((params["error"] as? [String: Any])?["message"] as? String) ?? "unknown error"
                throw CodexPlanError.rpcError(errMsg)
            } else if method == "turn/completed" {
                if let turn = params["turn"] as? [String: Any],
                   (turn["status"] as? String) == "failed" {
                    let errMsg = ((turn["error"] as? [String: Any])?["message"] as? String) ?? "turn failed"
                    throw CodexPlanError.rpcError(errMsg)
                }
                break
            }
        }
        let totalMs = Int(Date().timeIntervalSince(t0) * 1000)
        let modelTag = trimmedModel.isEmpty ? "默认订阅模型" : trimmedModel
        let clean = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        return "ChatGPT 订阅 (\(modelTag)) 已连通：\(clean.isEmpty ? "OK" : clean) (首字 \(ttftMs ?? totalMs)ms / 总 \(totalMs)ms)"
    }

    func sendTurnStreaming(
        prompt: String,
        accessibilitySummary: String,
        frameBase64JPEG: String,
        model: String,
        effort: String,
        onAction: @escaping @MainActor (AgentDecision) async -> Void
    ) async throws -> (plan: AgentPlan, firstActionMs: Int, totalMs: Int, usedPreviousID: Bool) {
        let startedAt = Date()
        try await ensureServerRunning()

        var userText = prompt
        if !accessibilitySummary.isEmpty {
            userText += "\n\(accessibilitySummary)"
        }

        let instructions = """
        你正在 AutoSky 中通过 Codex CLI 执行桌面操控规划，没有任何外部工具可用。
        不要尝试调用任何工具，直接以纯 JSON 文本输出下一步动作。

        \(ResponsesStreamClient.desktopSystemInstructions)
        """

        var threadParams: [String: Any] = [
            "baseInstructions": instructions,
            "sandbox": "read-only",
            "approvalPolicy": "never",
            "ephemeral": true,
            "config": ["web_search": "disabled"],
            "serviceName": "autosky"
        ]
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            threadParams["model"] = trimmedModel
        }

        let started = try await sendRPC(method: "thread/start", params: threadParams, timeoutSeconds: 300)
        guard let thread = started["thread"] as? [String: Any],
              let threadId = thread["id"] as? String, !threadId.isEmpty else {
            throw CodexPlanError.rpcError("thread/start 未返回 thread id")
        }

        let (stream, continuation) = AsyncStream<[String: Any]>.makeStream()
        stateLock.withLock {
            threadHandlers[threadId] = { msg in continuation.yield(msg) }
        }

        var turnId = ""
        var finished = false
        defer {
            stateLock.withLock { _ = threadHandlers.removeValue(forKey: threadId) }
            continuation.finish()
            if !turnId.isEmpty && !finished {
                let tid = threadId
                let tId = turnId
                Task { [weak self] in
                    _ = try? await self?.sendRPC(
                        method: "turn/interrupt",
                        params: ["threadId": tid, "turnId": tId],
                        timeoutSeconds: 5
                    )
                }
            }
        }

        let inputItems: [[String: Any]] = [
            ["type": "image", "url": "data:image/jpeg;base64,\(frameBase64JPEG)"],
            ["type": "text", "text": userText, "text_elements": []]
        ]
        var turnParams: [String: Any] = [
            "threadId": threadId,
            "input": inputItems
        ]
        let trimmedEffort = effort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEffort.isEmpty {
            turnParams["effort"] = trimmedEffort
        }

        let turnResp = try await sendRPC(method: "turn/start", params: turnParams, timeoutSeconds: 300)
        turnId = ((turnResp["turn"] as? [String: Any])?["id"] as? String) ?? ""

        var extractor = ResponsesActionExtractor()
        var fullText = ""
        var emittedCount = 0
        var firstActionMs: Int? = nil

        for await msg in stream {
            if Task.isCancelled { break }
            if msg["_closed"] as? Bool == true {
                throw CodexPlanError.processError((msg["_error"] as? String) ?? "Codex 进程意外中断")
            }

            let method = (msg["method"] as? String) ?? ""
            let params = (msg["params"] as? [String: Any]) ?? [:]

            // Refuse any unexpected server-initiated tool/approval request (fail closed)
            if let reqId = msg["id"] {
                if method.contains("Approval") || method.contains("requestApproval") {
                    let decision: [String: Any] = method.contains("/") ? ["decision": "cancel"] : ["decision": "abort"]
                    try? sendRawJSON(["id": reqId, "result": decision])
                } else {
                    try? sendRawJSON(["id": reqId, "error": ["code": -32601, "message": "not supported by AutoSky"]])
                }
                throw CodexPlanError.rpcError("Codex 请求了不允许的操作：\(method)")
            }

            if method == "item/started" {
                let kind = ((params["item"] as? [String: Any])?["type"] as? String) ?? ""
                if !kind.isEmpty && !Self.allowedItems.contains(kind) {
                    throw CodexPlanError.rpcError("Codex 尝试启动不允许的步骤类型：\(kind)")
                }
            } else if method == "item/agentMessage/delta" {
                if let delta = params["delta"] as? String, !delta.isEmpty {
                    fullText += delta
                    let ready = extractor.feed(delta)
                    for decision in ready {
                        if firstActionMs == nil {
                            firstActionMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                        }
                        emittedCount += 1
                        await onAction(decision)
                    }
                }
            } else if method == "error" && (params["willRetry"] as? Bool) != true {
                let errMsg = ((params["error"] as? [String: Any])?["message"] as? String) ?? "unknown error"
                throw CodexPlanError.rpcError(errMsg)
            } else if method == "turn/completed" {
                finished = true
                if let turn = params["turn"] as? [String: Any],
                   (turn["status"] as? String) == "failed" {
                    let errMsg = ((turn["error"] as? [String: Any])?["message"] as? String) ?? "turn failed"
                    throw CodexPlanError.rpcError(errMsg)
                }
                break
            }
        }

        let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CodexPlanError.emptyResponse
        }

        let plan = try ResponsesStreamClient.parsePlan(from: trimmed)
        if emittedCount == 0 {
            for decision in plan.actions {
                if firstActionMs == nil {
                    firstActionMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                }
                await onAction(decision)
            }
        }

        let totalMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        return (plan, firstActionMs ?? totalMs, totalMs, false)
    }
}
