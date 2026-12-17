import Foundation
import AppKit

@MainActor
final class SkydiveAgentEngine: ObservableObject {
    static let shared = SkydiveAgentEngine()

    @Published var status: AgentStatus = .idle
    @Published var currentGoal: String = ""
    @Published var stepCount: Int = 0
    @Published var logs: [AgentStepLog] = []
    @Published var lastAssistantMessage: String = ""
    @Published var planChecklist: [String] = []
    @Published var isLiveVoiceStreaming: Bool = false
    @Published var isUserSpeaking: Bool = false

    private let liveActions = LiveActionQueue()
    private var stopCaptureTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?
    private var historySummaries: [String] = []
    private var voiceMemoryTurns: [String] = []
    private var pendingInterjection: String?
    private var isPausedFlag: Bool = false

    private var omniRealtimeClient: OmniRealtimeStreamClient?
    private var lastKnownScreenSize: CGSize = CGSize(width: 1440, height: 900)
    private var lastExternalApp: NSRunningApplication?
    private var workspaceObserver: NSObjectProtocol?
    private let deadline = PlanningDeadline()
    @Published private(set) var progress = ""
    @Published private(set) var routeLabel = ""
    private var awaitingResponse = false
    private var previousAction = ""
    private var repeats = 0

    private func endWait() {
        deadline.cancel()
        progress = ""
    }

    private func beginWait(_ stage: String, timeoutSeconds: Int = 0) {
        progress = stage
        deadline.start(maxSeconds: 0) { [weak self] seconds in
            guard let self else { return }
            guard self.status.isActive else { self.endWait(); return }
            self.progress = "\(stage) · \(seconds)s"
        }
    }

    private init() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != myPID {
            lastExternalApp = front
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                Task { @MainActor in
                    self?.lastExternalApp = app
                }
            }
        }
    }

    /// Yields keyboard focus back to the user's previous external app before sending keys/clicks,
    /// so shortcuts like Cmd+W / Cmd+Q never hit AutoSky itself.
    private func restoreExternalAppFocusIfNeeded() async {
        let myPID = ProcessInfo.processInfo.processIdentifier
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == myPID else { return }
        NSApp.keyWindow?.resignKey()
        if let target = lastExternalApp, !target.isTerminated {
            target.activate(options: [.activateIgnoringOtherApps])
            for _ in 0..<6 {
                try? await Task.sleep(nanoseconds: 35_000_000)
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != myPID {
                    break
                }
            }
        } else {
            NSApp.deactivate()
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func submitInstruction(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if ["停止","取消","停下","stop"].contains(text.lowercased()) { emergencyStop(); return }
        if text == "暂停" { pauseExecution(reason: "已暂停"); return }
        let followup: Bool
        if case .waitingUser = status { followup = true } else { followup = status.isActive || status == .paused }
        if status.isActive {
            runTask?.cancel()
            teardownLiveTransport()
        }
        if followup && !currentGoal.isEmpty {
            pendingInterjection = text
        } else {
            pendingInterjection = nil
            currentGoal = text
        }
        isPausedFlag = false
        lastAssistantMessage = ""
        let title: String
        switch AppConfig.shared.engineMode {
        case .httpResponses: title = "Responses 指令"
        case .chatgptPlan: title = "ChatGPT 订阅指令"
        case .omniRealtime: title = "Realtime 指令"
        }
        appendLog(kind: .user, title: title, detail: text)
        startSession(resetHistory: !followup)
    }

    func toggleLiveVoiceSession() {
        if isLiveVoiceStreaming {
            emergencyStop(reason: "已关闭实时语音视频流")
            return
        }
        if status.isActive { emergencyStop(reason: "切换到实时语音") }
        currentGoal = ""
        historySummaries = []
        voiceMemoryTurns = []
        pendingInterjection = nil
        stepCount = 0
        lastAssistantMessage = ""
        isPausedFlag = false
        isLiveVoiceStreaming = true
        isUserSpeaking = false
        appendLog(kind: .system, title: "开启全双工语音流", detail: "麦克风 16kHz PCM + 桌面视频流已启动，请直接开口下达指令")
        OverlayState.shared.isSessionActive = AppConfig.shared.showOverlayAnnotations
        OverlayState.shared.statusBanner = "🎙️ 正在连接全双工语音视频流..."
        runTask?.cancel()
        status = .capturing
        routeLabel = "Realtime"
        beginWait("连接语音服务")
        runTask = Task { [weak self] in
            await self?.startOmniRealtimeSession()
        }
    }

    func togglePause() {
        if status.isActive {
            pauseExecution(reason: "用户手动暂停了执行")
        } else if status == .paused && !currentGoal.isEmpty {
            isPausedFlag = false
            appendLog(kind: .system, title: "继续执行", detail: currentGoal)
            startSession(resetHistory: false)
        }
    }

    func handlePhysicalMouseOverride() {
        guard AppConfig.shared.mouseOverrideEnabled, status.isActive else { return }
        pauseExecution(reason: "检测到物理鼠标移动，已自动交出控制权")
    }

    private func pauseExecution(reason: String) {
        isPausedFlag = true
        runTask?.cancel()
        runTask = nil
        teardownLiveTransport()
        status = .paused
        lastAssistantMessage = reason
        OverlayState.shared.clearAnnotation()
        OverlayState.shared.statusBanner = "\(reason) · 可随时继续或补充指令"
        appendLog(kind: .system, title: "已暂停", detail: reason)
    }

    func emergencyStop(reason: String = "已紧急停止") {
        isPausedFlag = false
        runTask?.cancel()
        runTask = nil
        pendingInterjection = nil
        teardownLiveTransport()
        if status != .idle {
            appendLog(kind: .system, title: "已停止", detail: reason)
        }
        status = .idle
        lastAssistantMessage = "已停止"
        planChecklist = []
        routeLabel = ""
        LiveScreenStreamService.setLastPointerNormPoint(nil)
        SpeechService.shared.stopSpeaking()
        OverlayState.shared.resetAll()
    }

    func clearLogs() {
        logs.removeAll()
        lastAssistantMessage = ""
        planChecklist = []
        ResponsesStreamClient.shared.resetSession()
    }

    private func teardownLiveTransport() {
        liveActions.cancelAll()
        RealtimeAudioCaptureService.shared.onPCMChunk = nil
        RealtimeAudioCaptureService.shared.stop()
        RealtimeAudioPlaybackService.shared.stop()
        isLiveVoiceStreaming = false
        isUserSpeaking = false
        endWait()
        awaitingResponse = false
        LiveScreenStreamService.shared.onFrame = nil
        omniRealtimeClient?.disconnect()
        omniRealtimeClient = nil
        let previousStop = stopCaptureTask
        stopCaptureTask = Task {
            await previousStop?.value
            await LiveScreenStreamService.shared.stopStreaming()
        }
    }

    private func startSession(resetHistory: Bool) {
        if !PermissionsManager.shared.hasScreenRecordingPermission {
            PermissionsManager.shared.requestScreenRecordingPermission()
        }
        if !PermissionsManager.shared.hasAccessibilityPermission {
            PermissionsManager.shared.requestAccessibilityPermission()
        }

        if resetHistory {
            historySummaries = []
            planChecklist = []
            stepCount = 0
            LiveScreenStreamService.setLastPointerNormPoint(nil)
        }

        OverlayState.shared.isSessionActive = AppConfig.shared.showOverlayAnnotations
        OverlayState.shared.statusBanner = "正在启动连续视频流..."

        runTask?.cancel()

        status = .capturing
        previousAction = ""
        repeats = 0
        switch AppConfig.shared.engineMode {
        case .httpResponses:
            routeLabel = "Responses SSE"
            beginWait("启动 Responses SSE")
            runTask = Task { [weak self] in
                await self?.runHTTPResponsesLoop()
            }
        case .chatgptPlan:
            routeLabel = "ChatGPT Plan"
            beginWait("启动 ChatGPT 订阅 (Codex)")
            runTask = Task { [weak self] in
                await self?.runHTTPResponsesLoop()
            }
        case .omniRealtime:
            routeLabel = "Realtime"
            beginWait("连接 Realtime")
            runTask = Task { [weak self] in
                await self?.startOmniRealtimeSession()
            }
        }
    }

    // MARK: - HTTP Combo Mode (/v1/responses + Keep-Alive + SSE Streaming + Codex Plan)

    @MainActor
    private final class HTTPRoundState {
        var terminalReply: String? = nil
        var askUserDecision: AgentDecision? = nil
        var executedSummaries: [String] = []
        var hitRepeatGuard = false
        var clickedNonInputInBatch = false
        var lastActionType: ActionType = .click
        var lastWaitDuration: Double? = nil
    }

    private func handleStreamedDecision(_ decision: AgentDecision, state: HTTPRoundState) async {
        guard !Task.isCancelled, !isPausedFlag, !state.hitRepeatGuard else { return }
        endWait()

        // Guard against blind typing right after clicking a non-Input button/tab
        if state.clickedNonInputInBatch && decision.action == .type && decision.elementId == nil && decision.x == nil {
            return
        }

        stepCount += 1
        state.executedSummaries.append(decision.shortSummary)
        state.lastActionType = decision.action
        state.lastWaitDuration = decision.duration

        switch decision.action {
        case .done:
            state.terminalReply = decision.message ?? (decision.thought.isEmpty ? "任务已完成" : decision.thought)
        case .askUser:
            state.askUserDecision = decision
        case .wait:
            status = .acting("等待界面响应")
            let sec = max(0.15, min(3.0, decision.duration ?? 0.4))
            try? await Task.sleep(nanoseconds: UInt64(sec * 1_000_000_000))
        default:
            if decision.action == .click {
                if let eid = decision.elementId,
                   let node = AccessibilityTreeService.shared.element(forId: eid),
                   node.role != "Input" {
                    state.clickedNonInputInBatch = true
                }
            }
            historySummaries.append(decision.shortSummary)
            await previewAndExecute(decision, screenSize: lastKnownScreenSize)
            let settleMs: UInt64 = (decision.action == .openApp || decision.action == .openURL) ? 450 : 120
            try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
        }
    }

    private func runHTTPResponsesLoop() async {
        await stopCaptureTask?.value
        guard !Task.isCancelled else { return }

        let config = AppConfig.shared
        let isChatGPTPlan = (config.engineMode == .chatgptPlan)
        let baseURL = config.httpBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = isChatGPTPlan
            ? (config.codexModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ChatGPT Plan" : config.codexModel.trimmingCharacters(in: .whitespacesAndNewlines))
            : config.httpModel.trimmingCharacters(in: .whitespacesAndNewlines)

        if !isChatGPTPlan {
            guard !baseURL.isEmpty, !model.isEmpty else {
                let msg = "请先在设置中填写 HTTP Base URL 和模型名称（如 gt-6.1-te-a）。"
                status = .error(msg)
                teardownLiveTransport()
                OverlayState.shared.resetAll()
                appendLog(kind: .error, title: "配置错误", detail: msg)
                return
            }
        }

        let captureMaxDim = max(1280, config.imageMaxDimension)
        let captureQuality = max(0.68, config.jpegQuality)

        status = .capturing
        do {
            try await LiveScreenStreamService.shared.startStreaming(
                fps: min(4.0, max(1.0, config.streamFPS)),
                maxDimension: captureMaxDim,
                jpegQuality: captureQuality
            )
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled { return }
            let msg = error.localizedDescription
            status = .error(msg)
            teardownLiveTransport()
            OverlayState.shared.resetAll()
            appendLog(kind: .error, title: "视频流启动失败", detail: msg)
            return
        }

        defer {
            endWait()
            let previousStop = stopCaptureTask
            stopCaptureTask = Task {
                await previousStop?.value
                await LiveScreenStreamService.shared.stopStreaming()
            }
        }

        var lastActionFinishedAt = Date.distantPast
        var isFirstRoundOfThisGoal = true
        var prematureDoneRejects = 0
        var needsSlowVerification = true

        while !Task.isCancelled && !isPausedFlag {
            guard stepCount < config.maxSteps else {
                pauseExecution(reason: "已达到最大步数限制（\(config.maxSteps) 步），已自动暂停。")
                return
            }

            // 1. Lock authoritative Set-of-Mark IDs FIRST so image badges & click lookup match 1:1
            status = .capturing
            let tree = config.useAccessibilityTree
                ? AccessibilityTreeService.shared.captureFrontmostSummary(
                    screenSize: lastKnownScreenSize,
                    targetApp: lastExternalApp
                )
                : ""

            // 2. Capture fresh frame (SCStream with static-desktop ScreenCaptureService fallback)
            let cutoff = max(lastActionFinishedAt, Date().addingTimeInterval(-0.05))
            LiveScreenStreamService.shared.requestImmediateFrame()
            let frames = await LiveScreenStreamService.shared.waitForFreshFrame(after: cutoff, timeoutSeconds: 0.28)
            guard !Task.isCancelled && !isPausedFlag else { return }

            let frameBase64: String
            if let latest = frames.last, latest.timestamp > cutoff {
                frameBase64 = latest.base64JPEG
                lastKnownScreenSize = latest.screenSize
            } else if let shot = try? await ScreenCaptureService.shared.captureMainDisplay(
                maxDimension: captureMaxDim,
                jpegQuality: captureQuality
            ) {
                frameBase64 = shot.base64JPEG
                lastKnownScreenSize = shot.screenSize
            } else if let fallback = frames.last {
                frameBase64 = fallback.base64JPEG
                lastKnownScreenSize = fallback.screenSize
            } else {
                pauseExecution(reason: "无法获取屏幕画面")
                return
            }

            guard !Task.isCancelled && !isPausedFlag else { return }

            // 3. Build structured prompt with persistent Plan-Act checklist
            var prompt: String
            var isSlowTriggerRound = false
            if let change = pendingInterjection, !change.isEmpty {
                prompt = "【用户最新纠偏优先】：\(change)"
                currentGoal = change
                pendingInterjection = nil
                isFirstRoundOfThisGoal = false
                isSlowTriggerRound = true
            } else if isFirstRoundOfThisGoal {
                prompt = "任务目标：\(currentGoal)\n若是多步骤或创作类任务，请先在 plan 字段拆解出完整子任务清单（[ ] 待做 / [x] 已完成）再开始执行。"
                isFirstRoundOfThisGoal = false
                isSlowTriggerRound = true
            } else {
                let recent = historySummaries.suffix(8).joined(separator: " → ")
                let checklistBlock = planChecklist.isEmpty
                    ? ""
                    : "\n当前任务清单（逐项核实并更新勾选，仍有 [ ] 时不要 done）：\n\(planChecklist.joined(separator: "\n"))"
                prompt = "总目标：\(currentGoal)\(checklistBlock)\n已执行：\(recent)\n请对照最新画面核实进度：严格围绕总目标推进下一步；所有要求全部完成才返回 done。"
            }

            let effectiveEffort: PlanningEffort
            if config.planningEffort == .adaptive {
                effectiveEffort = (isSlowTriggerRound || needsSlowVerification) ? .low : .none
            } else {
                effectiveEffort = config.planningEffort
            }
            needsSlowVerification = false

            status = .thinking
            let bannerPrefix = isChatGPTPlan ? "ChatGPT Plan (\(model))" : "Responses SSE (\(model))"
            OverlayState.shared.statusBanner = "\(bannerPrefix) · 流式规划中..."
            beginWait("等待 \(model) 响应", timeoutSeconds: isChatGPTPlan ? 45 : 25)

            let roundState = HTTPRoundState()

            do {
                let result: (plan: AgentPlan, firstActionMs: Int, totalMs: Int, usedPreviousID: Bool)
                if isChatGPTPlan {
                    result = try await CodexPlanStreamClient.shared.sendTurnStreaming(
                        prompt: prompt,
                        accessibilitySummary: tree,
                        frameBase64JPEG: frameBase64,
                        model: config.codexModel,
                        effort: config.codexEffort
                    ) { decision in
                        await self.handleStreamedDecision(decision, state: roundState)
                    }
                } else {
                    result = try await ResponsesStreamClient.shared.sendStatefulTurnStreaming(
                        prompt: prompt,
                        accessibilitySummary: tree,
                        frameBase64JPEG: frameBase64,
                        fastMode: config.fastMode,
                        baseURL: baseURL,
                        apiKey: apiKey,
                        model: model,
                        apiProtocol: config.httpAPIProtocol,
                        planningEffort: effectiveEffort
                    ) { decision in
                        await self.handleStreamedDecision(decision, state: roundState)
                    }
                }
                endWait()

                if roundState.executedSummaries.isEmpty && !result.plan.actions.isEmpty && !Task.isCancelled && !isPausedFlag {
                    for decision in result.plan.actions {
                        await self.handleStreamedDecision(decision, state: roundState)
                    }
                }

                if roundState.executedSummaries.isEmpty {
                    needsSlowVerification = true
                }

                if let updatedPlan = result.plan.plan, !updatedPlan.isEmpty {
                    let cleaned = updatedPlan.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !cleaned.isEmpty && cleaned != planChecklist {
                        planChecklist = cleaned
                        let doneCount = cleaned.filter { $0.hasPrefix("[x]") || $0.hasPrefix("[X]") || $0.hasPrefix("☑") || $0.hasPrefix("✅") }.count
                        appendLog(
                            kind: .thinking,
                            title: "📋 规划进度 (\(doneCount)/\(cleaned.count))",
                            detail: cleaned.joined(separator: " · ")
                        )
                    }
                }

                let thought = (result.plan.thought?.isEmpty == false ? result.plan.thought! : result.plan.actions.first?.thought) ?? ""
                let memTag = result.usedPreviousID ? " · 记忆命中" : ""
                let dualTag = (!isChatGPTPlan && config.planningEffort == .adaptive)
                    ? (effectiveEffort == .none ? " · ⚡快" : " · 🧠慢")
                    : ""
                let modePrefix = isChatGPTPlan ? "Codex" : "SSE"
                let summaryText = roundState.executedSummaries.isEmpty
                    ? "无可执行动作"
                    : roundState.executedSummaries.joined(separator: " → ")
                appendLog(
                    kind: .action,
                    title: "\(modePrefix) \(model) (首动作 \(result.firstActionMs)ms\(dualTag)\(memTag)) · \(summaryText)",
                    detail: thought
                )
            } catch {
                endWait()
                if Task.isCancelled { return }
                let msg = error.localizedDescription
                status = .error(msg)
                OverlayState.shared.resetAll()
                appendLog(kind: .error, title: isChatGPTPlan ? "ChatGPT 订阅调用失败" : "Responses 调用失败", detail: msg)
                return
            }

            if Task.isCancelled || isPausedFlag { return }

            if roundState.hitRepeatGuard {
                pauseExecution(reason: "检测到重复无效动作，已自动暂停")
                return
            }

            if let reply = roundState.terminalReply {
                let unchecked = planChecklist.filter { $0.hasPrefix("[ ]") || $0.hasPrefix("☐") }
                if !unchecked.isEmpty && prematureDoneRejects < 2 {
                    prematureDoneRejects += 1
                    needsSlowVerification = true
                    appendLog(
                        kind: .system,
                        title: "继续完成剩余规划项",
                        detail: "清单仍有未完成项：\(unchecked.joined(separator: " / "))"
                    )
                    historySummaries.append("核查未完成：\(unchecked.first ?? "")")
                    continue
                }
                lastAssistantMessage = reply
                status = .idle
                OverlayState.shared.resetAll()
                appendLog(kind: .done, title: "任务完成", detail: reply)
                if config.speakResponses || SpeechService.shared.isContinuousMode {
                    SpeechService.shared.speak(reply)
                }
                return
            }

            if let decision = roundState.askUserDecision {
                let question = decision.message ?? decision.thought
                lastAssistantMessage = question
                status = .waitingUser(question)
                if config.showOverlayAnnotations {
                    OverlayState.shared.showAction(
                        point: decision.targetScreenPoint(screenSize: lastKnownScreenSize),
                        rect: decision.resolvedScreenRect(screenSize: lastKnownScreenSize),
                        label: question,
                        actionType: .askUser
                    )
                }
                appendLog(kind: .system, title: "等待确认", detail: question)
                if config.speakResponses || SpeechService.shared.isContinuousMode {
                    SpeechService.shared.speak(question)
                }
                return
            }

            lastActionFinishedAt = Date()
            LiveScreenStreamService.shared.requestImmediateFrame()

            if roundState.lastActionType != .wait {
                let delaySec = config.fastMode ? min(0.12, config.stepDelaySeconds) : max(0.15, config.stepDelaySeconds)
                if delaySec > 0.02 {
                    try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
                }
            } else if let waitSec = roundState.lastWaitDuration, waitSec > 0 {
                try? await Task.sleep(nanoseconds: UInt64(min(2.0, waitSec) * 1_000_000_000))
            }
        }
    }

    private func startOmniRealtimeSession() async {
        await stopCaptureTask?.value
        guard !Task.isCancelled else { return }
        let config = AppConfig.shared
        let wsURL = config.realtimeWSURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.realtimeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !wsURL.isEmpty else {
            let msg = "请先在设置中填写 Realtime WebSocket URL。"
            status = .error(msg)
            teardownLiveTransport()
            OverlayState.shared.resetAll()
            appendLog(kind: .error, title: "配置错误", detail: msg)
            return
        }

        status = .capturing
        do {
            try await LiveScreenStreamService.shared.startStreaming(
                fps: min(4, max(1, config.streamFPS)),
                maxDimension: min(1024, config.imageMaxDimension),
                jpegQuality: min(0.58, config.jpegQuality)
            )
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled { return }
            let msg = error.localizedDescription
            status = .error(msg)
            teardownLiveTransport()
            OverlayState.shared.resetAll()
            appendLog(kind: .error, title: "视频流启动失败", detail: msg)
            return
        }

        let client = OmniRealtimeStreamClient()
        self.omniRealtimeClient = client

        client.onSessionReady = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                self.endWait()
                if !self.currentGoal.isEmpty || self.pendingInterjection != nil {
                    var prompt = "任务：\(self.currentGoal)"
                    if let change = self.pendingInterjection {
                        prompt += "\n用户最新指示优先：\(change)"
                        self.currentGoal = change
                        self.pendingInterjection = nil
                    }
                    self.liveActions.enqueue { await self.requestVisualTurn(client, prompt: prompt) }
                }
                guard self.isLiveVoiceStreaming else { return }
                client.sendContextText(OmniRealtimeStreamClient.voiceInstructions)
                // Start live 16kHz PCM16 microphone streaming straight into WebSocket!
                // Suppress mic upload briefly while model audio is playing to prevent speaker echo self-triggering.
                RealtimeAudioCaptureService.shared.onPCMChunk = { [weak client] pcmData in
                    if RealtimeAudioPlaybackService.shared.isRecentlyPlaying {
                        return
                    }
                    client?.sendAudioChunk(base64PCM16: pcmData.base64EncodedString())
                }
                do {
                    try RealtimeAudioCaptureService.shared.start()
                    self.isLiveVoiceStreaming = true
                    if let first = LiveScreenStreamService.shared.latestFrames(count: 1).last {
                        client.sendVideoFrame(base64JPEG: first.base64JPEG, captured: first.capturedUptime)
                    }
                    self.status = .capturing
                    OverlayState.shared.statusBanner = "🎙️ 全双工语音+视频已就绪 · 请直接说话..."
                    self.appendLog(kind: .system, title: "Realtime 语音流已就绪", detail: "直接说话即可操控桌面，随时可开口打断")
                } catch {
                    let msg = error.localizedDescription
                    self.status = .error(msg)
                    self.teardownLiveTransport()
                    OverlayState.shared.resetAll()
                    self.appendLog(kind: .error, title: "麦克风启动失败", detail: msg)
                }
            }
        }

        client.onSpeechStarted = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                self.liveActions.cancelAll()
                // Instant barge-in: cut off model voice output as soon as user speaks
                RealtimeAudioPlaybackService.shared.flushForBargeIn()
                self.isUserSpeaking = true
                self.endWait()
                self.awaitingResponse = false
                self.status = .capturing
                // Refresh authoritative Set-of-Mark IDs once when user starts speaking so outgoing frames match IDs 1:1
                if AppConfig.shared.useAccessibilityTree {
                    _ = AccessibilityTreeService.shared.captureFrontmostSummary(
                        screenSize: self.lastKnownScreenSize,
                        targetApp: self.lastExternalApp
                    )
                    LiveScreenStreamService.shared.requestImmediateFrame()
                }
                OverlayState.shared.statusBanner = "🎙️ 正在聆听你的语音指令..."
            }
        }

        client.onAudioDelta = { [weak self, weak client] audioB64 in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                if self.isLiveVoiceStreaming && AppConfig.shared.speakResponses {
                    RealtimeAudioPlaybackService.shared.enqueuePCM16Base64(audioB64)
                }
            }
        }

        client.onReconnecting = { [weak self, weak client] attempt in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                self.liveActions.cancelAll()
                self.awaitingResponse = false
                guard self.isLiveVoiceStreaming else { self.pauseExecution(reason: "Realtime 连接中断，请核实进度后继续"); return }
                self.beginWait("语音重连")
                OverlayState.shared.statusBanner = "长连接抖动，正在自动重连（第 \(attempt) 次）..."
                self.appendLog(kind: .system, title: "自动重连", detail: "正在尝试第 \(attempt) 次恢复 Realtime 长连接...")
            }
        }

        client.onReconnected = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                self.endWait()
                self.status = .capturing
                OverlayState.shared.statusBanner = self.isLiveVoiceStreaming
                    ? "🎙️ 长连接已恢复 · 请继续说话"
                    : "Realtime 长连接已恢复"
                self.appendLog(kind: .system, title: "重连成功", detail: "Realtime 长连接已自动恢复")
            }
        }

        client.onSpeechStopped = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                self.isUserSpeaking = false
                self.stepCount = 0
                self.repeats = 0
                self.historySummaries = []
                self.awaitingResponse = true
                self.beginWait("等待语音理解")
                self.status = .thinking
                OverlayState.shared.statusBanner = "正在结合画面与语音规划动作..."
            }
        }

        client.onUserTranscriptDelta = { [weak self, weak client] partial in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                OverlayState.shared.statusBanner = "🎙️ \(partial)"
                self.lastAssistantMessage = "🎙️ \(partial)"
            }
        }

        client.onUserTranscript = { [weak self, weak client] transcript in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                if ["停止", "停下", "取消", "停止。"].contains(transcript) { self.emergencyStop(); return }
                self.currentGoal = transcript
                self.voiceMemoryTurns.append("用户：\(transcript)")
                if self.voiceMemoryTurns.count > 8 {
                    self.voiceMemoryTurns.removeFirst(self.voiceMemoryTurns.count - 8)
                }
                self.appendLog(kind: .user, title: "🎙️ 语音指令", detail: transcript)
            }
        }

        client.onTextDelta = { [weak self, weak client] text in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                self.lastAssistantMessage = text
            }
        }

        client.onToolCalls = { [weak self, weak client] calls in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client,
                      !self.isUserSpeaking, !calls.isEmpty else { return }
                self.awaitingResponse = false
                self.endWait()
                self.liveActions.enqueue { await self.executeRealtimeToolCalls(calls, client: client) }
            }
        }

        client.onTextCompleted = { [weak self, weak client] text in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client,
                      self.awaitingResponse, !self.isUserSpeaking else { return }
                self.awaitingResponse = false
                self.endWait()
                if let plan = RealtimePlan.parse(text) {
                    self.liveActions.enqueue { await self.executeRealtime(plan, client: client) }
                } else if text.contains("{") || text.hasPrefix("[") {
                    self.pauseExecution(reason: "实时模型返回了无效动作，未执行")
                } else {
                    self.finishRealtime(text)
                }
            }
        }

        client.onError = { [weak self, weak client] errMsg in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                if self.status.isActive {
                    self.status = .error(errMsg)
                    self.teardownLiveTransport()
                    OverlayState.shared.resetAll()
                    self.appendLog(kind: .error, title: "Realtime 流错误", detail: errMsg)
                }
            }
        }

        LiveScreenStreamService.shared.onFrame = { [weak self, weak client] frame in
            Task { @MainActor in
                self?.lastKnownScreenSize = frame.screenSize
            }
            client?.sendVideoFrame(base64JPEG: frame.base64JPEG, captured: frame.capturedUptime)
        }

        do {
            try client.connect(wsBaseURL: wsURL, apiKey: apiKey, model: model, voice: isLiveVoiceStreaming)
        } catch {
            let msg = error.localizedDescription
            status = .error(msg)
            teardownLiveTransport()
            OverlayState.shared.resetAll()
            appendLog(kind: .error, title: "Realtime 连接失败", detail: msg)
        }
    }

    private func awaitLiveScreen(_ client: OmniRealtimeStreamClient) async -> Bool {
        let cutoff = LiveFramePump.now
        let stream = LiveScreenStreamService.shared
        stream.requestImmediateFrame()
        OverlayState.shared.statusBanner = "正在发送操作后的画面…"
        // ScreenCaptureKit may not deliver a complete sample on a static desktop.
        let fallback = Task { @MainActor [weak self, weak client] in
            do {
                try await Task.sleep(nanoseconds: 450_000_000)
                guard let self, let client, self.omniRealtimeClient === client,
                      (stream.latestFrames(count: 1).last?.capturedUptime ?? 0) <= cutoff else { return }
                let start = LiveFramePump.now
                let shot = try await ScreenCaptureService.shared.captureMainDisplay(
                    maxDimension: min(1024, AppConfig.shared.imageMaxDimension),
                    jpegQuality: min(0.58, AppConfig.shared.jpegQuality))
                guard !Task.isCancelled, self.omniRealtimeClient === client else { return }
                self.lastKnownScreenSize = shot.screenSize
                client.sendVideoFrame(base64JPEG: shot.base64JPEG, captured: start)
            } catch { /* The main wait handles missing frames and cancellation. */ }
        }
        defer { fallback.cancel() }
        let receipt = await client.liveFrames.wait(after: cutoff, timeout: 4)
        guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return false }
        guard let receipt else {
            pauseExecution(reason: "未能确认新画面已发出，已暂停以避免重复操作")
            return false
        }
        let captureMS = Int((receipt.captured - cutoff) * 1000)
        let sendMS = Int((receipt.sent - cutoff) * 1000)
        appendLog(kind: .system, title: "画面 #\(receipt.sequence) 已发出",
                  detail: "动作结束至采集 \(captureMS) ms，至 WebSocket 写入完成 \(sendMS) ms")
        return true
    }

    private func requestVisualTurn(_ client: OmniRealtimeStreamClient, prompt: String) async {
        guard !Task.isCancelled, omniRealtimeClient === client else { return }
        status = .capturing
        beginWait("发送最新画面")
        // Capture authoritative Set-of-Mark IDs FIRST, then capture the frame so badges on the image,
        // text list, and click lookup are guaranteed 100% identical!
        let tree = AppConfig.shared.useAccessibilityTree
            ? AccessibilityTreeService.shared.captureFrontmostSummary(screenSize: lastKnownScreenSize, targetApp: lastExternalApp) : ""
        var turnImage: String?
        if client.needsSpeechMarker {
            let cutoff = Date()
            LiveScreenStreamService.shared.requestImmediateFrame()
            let frames = await LiveScreenStreamService.shared.waitForFreshFrame(after: cutoff, timeoutSeconds: 0.45)
            guard !Task.isCancelled else { return }
            if let latest = frames.last, latest.timestamp > cutoff {
                turnImage = latest.base64JPEG
                lastKnownScreenSize = latest.screenSize
            } else {
                guard let shot = try? await ScreenCaptureService.shared.captureMainDisplay(
                    maxDimension: min(1024, AppConfig.shared.imageMaxDimension), jpegQuality: 0.58) else {
                    if !Task.isCancelled { pauseExecution(reason: "无法取得新画面") }
                    return
                }
                turnImage = shot.base64JPEG
                lastKnownScreenSize = shot.screenSize
            }
        } else {
            guard await awaitLiveScreen(client) else { return }
        }
        guard !Task.isCancelled, omniRealtimeClient === client else { return }
        let history = historySummaries.suffix(5).joined(separator: " → ")
        awaitingResponse = true
        status = .thinking
        beginWait("等待 Realtime 动作")
        let baseInst = client.supportsNativeTools
            ? OmniRealtimeStreamClient.voiceInstructions
            : OmniRealtimeStreamClient.jsonOnlyInstructions
        let instruction = "\(baseInst)\n\(prompt)\n近期操作：\(history)\n当前控件数据：\(tree)\n严格忽略触发语音 Look at the picture，立即按上述任务输出动作。"
        if let turnImage {
            client.requestAutomaticTurn(instruction, image: turnImage)
        } else {
            client.requestTurn(instruction)
        }
    }

    private func finishRealtime(_ message: String) {
        lastAssistantMessage = message
        appendLog(kind: .done, title: "Realtime 回复", detail: message)
        currentGoal = ""
        if isLiveVoiceStreaming {
            status = .capturing
            OverlayState.shared.statusBanner = message
        } else {
            if AppConfig.shared.speakResponses { SpeechService.shared.speak(message) }
            status = .idle
            teardownLiveTransport()
            OverlayState.shared.resetAll()
        }
    }

    private func decisions(from call: RealtimeToolCall) -> [AgentDecision] {
        let rawData = call.argumentsJSON.data(using: .utf8) ?? Data()
        let args = (try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]) ?? [:]

        func intVal(_ keys: String...) -> Int? {
            for k in keys {
                if let v = args[k] as? Int { return v }
                if let d = args[k] as? Double { return Int(d) }
                if let s = args[k] as? String, let v = Int(s) { return v }
            }
            return nil
        }
        func dblVal(_ keys: String...) -> Double? {
            for k in keys {
                if let v = args[k] as? Double { return v }
                if let i = args[k] as? Int { return Double(i) }
                if let s = args[k] as? String, let v = Double(s) { return v }
            }
            return nil
        }
        func strVal(_ keys: String...) -> String? {
            for k in keys {
                if let v = args[k] as? String, !v.isEmpty { return v }
            }
            return nil
        }

        let name = call.name.lowercased()
        switch name {
        case "click":
            let btn = (strVal("button") ?? "left").lowercased()
            let actionType: ActionType = btn == "right" ? .rightClick : (btn == "double" ? .doubleClick : .click)
            return [AgentDecision(
                thought: strVal("label") ?? "点击目标",
                action: actionType,
                elementId: intVal("id", "element_id"),
                x: dblVal("x"),
                y: dblVal("y"),
                label: strVal("label")
            )]
        case "double_click":
            return [AgentDecision(
                thought: strVal("label") ?? "双击目标",
                action: .doubleClick,
                elementId: intVal("id", "element_id"),
                x: dblVal("x"),
                y: dblVal("y"),
                label: strVal("label")
            )]
        case "right_click":
            return [AgentDecision(
                thought: strVal("label") ?? "右键点击",
                action: .rightClick,
                elementId: intVal("id", "element_id"),
                x: dblVal("x"),
                y: dblVal("y"),
                label: strVal("label")
            )]
        case "type_text", "type":
            let txt = strVal("text") ?? ""
            var out: [AgentDecision] = [
                AgentDecision(
                    thought: "输入「\(txt)」",
                    action: .type,
                    elementId: intVal("id", "element_id"),
                    x: dblVal("x"),
                    y: dblVal("y"),
                    text: txt,
                    label: strVal("label")
                )
            ]
            if (args["press_enter"] as? Bool) == true {
                out.append(AgentDecision(thought: "回车提交", action: .hotkey, keys: ["enter"], label: "回车"))
            }
            return out
        case "hotkey":
            let keys = (args["keys"] as? [String]) ?? []
            return [AgentDecision(thought: "快捷键", action: .hotkey, keys: keys)]
        case "scroll":
            return [AgentDecision(
                thought: "滚动页面",
                action: .scroll,
                x: dblVal("x"),
                y: dblVal("y"),
                deltaY: intVal("delta_y") ?? -5
            )]
        case "open_app":
            let app = strVal("app_name", "text", "app") ?? ""
            return [AgentDecision(thought: "打开应用 \(app)", action: .openApp, text: app, label: app)]
        case "close_app":
            let app = strVal("app_name", "text", "app") ?? ""
            return [AgentDecision(thought: "关闭应用 \(app)", action: .closeApp, text: app, label: app)]
        case "open_url":
            let url = strVal("url", "text") ?? ""
            let browser = strVal("browser")
            return [AgentDecision(thought: browser ?? "打开网址", action: .openURL, text: url, label: browser ?? url)]
        case "annotate":
            return [AgentDecision(
                thought: strVal("label") ?? "标注",
                action: .annotate,
                elementId: intVal("id", "element_id"),
                x: dblVal("x"),
                y: dblVal("y"),
                label: strVal("label")
            )]
        case "wait":
            return [AgentDecision(thought: "等待", action: .wait, duration: dblVal("duration") ?? 0.5)]
        case "ask_user":
            let msg = strVal("message") ?? "请确认是否继续"
            return [AgentDecision(thought: msg, action: .askUser, message: msg)]
        case "finish_task", "done":
            let msg = strVal("message") ?? "任务已完成"
            return [AgentDecision(thought: msg, action: .done, message: msg)]
        default:
            return []
        }
    }

    private func executeRealtimeToolCalls(_ calls: [RealtimeToolCall], client: OmniRealtimeStreamClient) async {
        guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return }

        var toolOutputs: [(callId: String, outputJSON: String)] = []
        var terminalFinishMessage: String? = nil
        var pendingAskDecision: AgentDecision? = nil

        for call in calls {
            guard !Task.isCancelled, omniRealtimeClient === client else { return }
            let mapped = decisions(from: call)
            if mapped.isEmpty {
                toolOutputs.append((call.callId, "{\"ok\":false,\"error\":\"unsupported tool: \(call.name)\"}"))
                continue
            }

            var executedNames: [String] = []
            for action in mapped {
                guard !Task.isCancelled, omniRealtimeClient === client else { return }
                guard stepCount < AppConfig.shared.maxSteps else {
                    pauseExecution(reason: "已到步骤上限")
                    return
                }
                stepCount += 1

                switch action.action {
                case .done:
                    terminalFinishMessage = action.message ?? "任务已完成"
                    executedNames.append("完成")
                case .askUser:
                    pendingAskDecision = action
                    executedNames.append("请求确认")
                case .wait:
                    status = .acting("等待界面响应")
                    try? await Task.sleep(nanoseconds: UInt64(max(0.1, min(3.0, action.duration ?? 0.5)) * 1e9))
                    executedNames.append("等待")
                default:
                    appendLog(kind: .action, title: "🔧 工具调用 · \(call.name)", detail: action.shortSummary)
                    await previewAndExecute(action, screenSize: lastKnownScreenSize)
                    guard !Task.isCancelled else { return }
                    historySummaries.append(action.shortSummary)
                    executedNames.append(action.shortSummary)
                    let settleMs: UInt64 = (action.action == .openApp || action.action == .openURL) ? 450 : 140
                    try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
                }
            }

            let summary = executedNames.joined(separator: " → ")
            let payload: [String: Any] = ["ok": true, "executed": summary]
            let jsonStr = (try? JSONSerialization.data(withJSONObject: payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":true}"
            toolOutputs.append((call.callId, jsonStr))
        }

        if let msg = terminalFinishMessage {
            client.sendToolOutputs(toolOutputs, triggerResponse: false)
            finishRealtime(msg)
            return
        }

        if let ask = pendingAskDecision {
            client.sendToolOutputs(toolOutputs, triggerResponse: false)
            let question = ask.message ?? ask.thought
            lastAssistantMessage = question
            status = .waitingUser(question)
            if AppConfig.shared.showOverlayAnnotations {
                OverlayState.shared.showAction(
                    point: ask.targetScreenPoint(screenSize: lastKnownScreenSize),
                    rect: ask.resolvedScreenRect(screenSize: lastKnownScreenSize),
                    label: question,
                    actionType: .askUser
                )
            }
            appendLog(kind: .system, title: "等待确认", detail: question)
            return
        }

        // Refresh Set-of-Mark AX tree + push a fresh screen frame before returning tool outputs to Qwen Realtime
        let freshTree = AppConfig.shared.useAccessibilityTree
            ? AccessibilityTreeService.shared.captureFrontmostSummary(
                screenSize: lastKnownScreenSize,
                targetApp: lastExternalApp
            )
            : ""
        LiveScreenStreamService.shared.requestImmediateFrame()
        try? await Task.sleep(nanoseconds: 180_000_000)
        if let latest = LiveScreenStreamService.shared.latestFrames(count: 1).last {
            lastKnownScreenSize = latest.screenSize
            client.sendVideoFrame(base64JPEG: latest.base64JPEG, captured: latest.capturedUptime)
        }

        if !freshTree.isEmpty, let last = toolOutputs.popLast() {
            var obj = (try? JSONSerialization.jsonObject(with: Data(last.outputJSON.utf8)) as? [String: Any]) ?? ["ok": true]
            obj["ui_tree"] = freshTree
            let enriched = (try? JSONSerialization.data(withJSONObject: obj)).flatMap { String(data: $0, encoding: .utf8) } ?? last.outputJSON
            toolOutputs.append((last.callId, enriched))
        }

        guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return }
        awaitingResponse = true
        status = .thinking
        beginWait("等待 Realtime 工具反馈")
        OverlayState.shared.statusBanner = "工具执行完成，等待模型下一步调度..."
        client.sendToolOutputs(toolOutputs, triggerResponse: true)
    }

    private func executeRealtime(_ plan: AgentPlan, client: OmniRealtimeStreamClient) async {
        let batch = Array(plan.actions.prefix(3))
        for (index, action) in batch.enumerated() {
            guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return }
            guard stepCount < AppConfig.shared.maxSteps else { pauseExecution(reason: "已到步骤上限"); return }
            stepCount += 1
            switch action.action {
            case .done:
                finishRealtime(action.message ?? "已完成")
                return
            case .askUser:
                let question = action.message ?? "请确认下一步"
                teardownLiveTransport()
                status = .waitingUser(question)
                lastAssistantMessage = question
                appendLog(kind: .system, title: "等待确认", detail: question)
                return
            case .wait:
                status = .acting("等待界面响应")
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, min(3, action.duration ?? 0.4)) * 1e9))
            default:
                appendLog(kind: .action, title: "Realtime 第 \(stepCount) 步", detail: action.shortSummary)
                await previewAndExecute(action, screenSize: lastKnownScreenSize)
                guard !Task.isCancelled else { return }
                historySummaries.append(action.shortSummary)
                if index < batch.count - 1 {
                    let settleMs: UInt64
                    switch action.action {
                    case .openApp, .openURL: settleMs = 450
                    case .click, .doubleClick, .hotkey: settleMs = 140
                    default: settleMs = 80
                    }
                    try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
                }
            }
        }
        if !AppConfig.shared.fastMode { try? await Task.sleep(nanoseconds: UInt64(max(0,min(2,AppConfig.shared.stepDelaySeconds))*1e9)) }
        await requestVisualTurn(client, prompt: "请根据新画面核实上一步，继续原任务或返回 done。")
    }

    private func previewAndExecute(_ decision: AgentDecision, screenSize: CGSize) async {
        let config = AppConfig.shared
        let targetPoint = decision.targetScreenPoint(screenSize: screenSize)
        let endPoint = decision.endScreenPoint(screenSize: screenSize)
        let highlightRect = decision.resolvedScreenRect(screenSize: screenSize)

        status = .acting(decision.shortSummary)
        if config.showOverlayAnnotations {
            OverlayState.shared.isSessionActive = true
            OverlayState.shared.showAction(
                point: targetPoint,
                endPoint: endPoint,
                rect: highlightRect,
                label: decision.shortSummary,
                actionType: decision.action
            )
            if !config.fastMode {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
        }

        if Task.isCancelled { return }
        await executeDecision(decision, screenSize: screenSize)
    }

    private func recordLastPointer(_ screenPoint: CGPoint?, screenSize: CGSize) {
        guard let p = screenPoint, screenSize.width > 1, screenSize.height > 1 else { return }
        let normX = max(0, min(1000, (p.x / screenSize.width) * 1000.0))
        let normY = max(0, min(1000, (p.y / screenSize.height) * 1000.0))
        LiveScreenStreamService.setLastPointerNormPoint(CGPoint(x: normX, y: normY))
    }

    private func executeDecision(_ decision: AgentDecision, screenSize: CGSize) async {
        let controller = InputController.shared
        let point = decision.targetScreenPoint(screenSize: screenSize)

        switch decision.action {
        case .click:
            if let p = point {
                recordLastPointer(p, screenSize: screenSize)
                await controller.click(at: p)
            }
        case .doubleClick:
            if let p = point {
                recordLastPointer(p, screenSize: screenSize)
                await controller.doubleClick(at: p)
            }
        case .rightClick:
            if let p = point {
                recordLastPointer(p, screenSize: screenSize)
                await controller.rightClick(at: p)
            }
        case .move:
            if let p = point {
                recordLastPointer(p, screenSize: screenSize)
                controller.move(to: p)
            }
        case .drag:
            if let start = point, let end = decision.endScreenPoint(screenSize: screenSize) {
                recordLastPointer(end, screenSize: screenSize)
                await controller.drag(from: start, to: end)
            }
        case .type:
            if let p = point {
                recordLastPointer(p, screenSize: screenSize)
                await controller.click(at: p)
                try? await Task.sleep(nanoseconds: 70_000_000)
            } else {
                await restoreExternalAppFocusIfNeeded()
            }
            if let text = decision.text {
                await controller.typeText(text)
            }
        case .hotkey:
            await restoreExternalAppFocusIfNeeded()
            if let keys = decision.keys {
                let lowerKeys = Set(keys.map { $0.lowercased() })
                let isCmdQ = lowerKeys.contains("q") && (lowerKeys.contains("cmd") || lowerKeys.contains("command") || lowerKeys.contains("meta")) && lowerKeys.count == 2
                if isCmdQ,
                   let front = NSWorkspace.shared.frontmostApplication,
                   front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    // Chrome (and some Electron apps) enable "Hold ⌘Q to Quit" so a single CGEvent ⌘Q is ignored.
                    // Calling terminate() cleanly sends kAEQuitApplication to the frontmost external app.
                    front.terminate()
                } else {
                    await controller.pressHotkey(keys)
                }
            }
        case .scroll:
            let scrollPoint = point ?? CGPoint(x: screenSize.width * 0.5, y: screenSize.height * 0.5)
            await restoreExternalAppFocusIfNeeded()
            await controller.scroll(at: scrollPoint, deltaY: decision.deltaY ?? -8)
        case .openApp:
            if let appName = (decision.text ?? decision.label)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !appName.isEmpty {
                await openNativeApp(named: appName)
            }
        case .closeApp:
            if let appName = (decision.text ?? decision.label)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !appName.isEmpty {
                await closeNativeApp(named: appName)
            }
        case .openURL:
            if let raw = (decision.text ?? decision.label)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                let normalized = raw.contains("://") ? raw : "https://\(raw)"
                await openNativeURL(normalized, hint: "\(decision.label ?? "") \(decision.thought)")
            }
        case .annotate:
            try? await Task.sleep(nanoseconds: 800_000_000)
        case .wait, .done, .askUser:
            break
        }
    }

    private static let appAliases: [String: String] = [
        "浏览器": "Safari",
        "safari浏览器": "Safari",
        "chrome": "Google Chrome",
        "谷歌": "Google Chrome",
        "谷歌浏览器": "Google Chrome",
        "火狐": "Firefox",
        "火狐浏览器": "Firefox",
        "firefox": "Firefox",
        "访达": "Finder",
        "终端": "Terminal",
        "备忘录": "Notes",
        "计算器": "Calculator",
        "音乐": "Music",
        "网易云音乐": "NeteaseMusic",
        "微信": "WeChat",
        "企业微信": "WeCom",
        "飞书": "Lark",
        "钉钉": "DingTalk",
        "设置": "System Settings",
        "系统设置": "System Settings",
        "vscode": "Visual Studio Code",
    ]

    private func normalizedAppQuery(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = trimmed.replacingOccurrences(of: " ", with: "").lowercased()
        return Self.appAliases[compact] ?? Self.appAliases[trimmed.lowercased()] ?? Self.appAliases[trimmed] ?? trimmed
    }

    private func resolveInstalledAppURL(named rawName: String) -> URL? {
        let fm = FileManager.default
        let resolved = normalizedAppQuery(rawName)
        let queries = [
            resolved.lowercased().replacingOccurrences(of: " ", with: ""),
            rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "")
        ].filter { !$0.isEmpty }

        let searchDirs = [
            "/Applications",
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
            "/System/Applications",
            "/System/Applications/Utilities"
        ]

        var allApps: [(url: URL, fileName: String, displayName: String)] = []
        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let fullPath = (dir as NSString).appendingPathComponent(item)
                let base = String(item.dropLast(4)).lowercased().replacingOccurrences(of: " ", with: "")
                let disp = fm.displayName(atPath: fullPath)
                    .replacingOccurrences(of: ".app", with: "")
                    .lowercased()
                    .replacingOccurrences(of: " ", with: "")
                allApps.append((URL(fileURLWithPath: fullPath), base, disp))
            }
        }

        // 1. Exact match on bundle filename or localized macOS display name (e.g. "京ME" -> ME.app)
        for q in queries {
            if let hit = allApps.first(where: { $0.fileName == q || $0.displayName == q }) {
                return hit.url
            }
        }
        // 2. Fuzzy substring match
        for q in queries where q.count >= 2 {
            if let hit = allApps.first(where: { $0.fileName.contains(q) || $0.displayName.contains(q) }) {
                return hit.url
            }
        }
        return nil
    }

    private func closeNativeApp(named rawName: String) async {
        let target = normalizedAppQuery(rawName)
        let lowerTarget = target.lowercased().replacingOccurrences(of: " ", with: "")
        let lowerRaw = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "")
        let resolvedBundleID = resolveInstalledAppURL(named: rawName).flatMap { Bundle(url: $0)?.bundleIdentifier?.lowercased() }
        let myPID = ProcessInfo.processInfo.processIdentifier

        let matches = NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != myPID, !app.isTerminated else { return false }
            let name = (app.localizedName ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            if let bid = resolvedBundleID, !bid.isEmpty, bundle == bid { return true }
            return name == lowerTarget || name == lowerRaw || name.contains(lowerTarget) || bundle.contains(lowerTarget)
        }
        for app in matches {
            app.terminate()
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
    }

    private func openNativeURL(_ urlString: String, hint: String) async {
        let lowerHint = hint.lowercased()
        let browserName: String?
        if lowerHint.contains("firefox") || hint.contains("火狐") {
            browserName = "Firefox"
        } else if lowerHint.contains("safari") {
            browserName = "Safari"
        } else if lowerHint.contains("chrome") || hint.contains("谷歌") {
            browserName = "Google Chrome"
        } else if lowerHint.contains("edge") {
            browserName = "Microsoft Edge"
        } else if lowerHint.contains("arc") {
            browserName = "Arc"
        } else if let frontName = lastExternalApp?.localizedName,
                  ["Firefox", "Safari", "Google Chrome", "Microsoft Edge", "Arc", "Brave Browser"].contains(frontName) {
            browserName = frontName
        } else {
            browserName = nil
        }

        if let browser = browserName {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", browser, urlString]
            try? proc.run()
        } else if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
        try? await Task.sleep(nanoseconds: 450_000_000)
    }

    private func openNativeApp(named name: String) async {
        if let appURL = resolveInstalledAppURL(named: name) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.hidesOthers = false
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
            // Also explicitly unhide & activate if already running
            if let bid = Bundle(url: appURL)?.bundleIdentifier,
               let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bid }) {
                running.unhide()
                running.activate(options: [.activateIgnoringOtherApps])
            }
        } else {
            let resolved = normalizedAppQuery(name)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", resolved]
            try? proc.run()
        }
        // Wait briefly for window to come to foreground before next visual verification frame
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    private func appendLog(kind: AgentStepLog.Kind, title: String, detail: String) {
        logs.append(AgentStepLog(stepIndex: stepCount, kind: kind, title: title, detail: detail))
        if logs.count > 80 {
            logs.removeFirst(logs.count - 80)
        }
    }
}
