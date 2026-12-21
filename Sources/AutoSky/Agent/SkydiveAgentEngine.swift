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
    @Published var liveAudioLevel: CGFloat = 0

    private let liveActions = LiveActionQueue()
    private var stopCaptureTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?
    private var retiringRunTask: Task<Void, Never>?
    private var latestTranscriptFallback: String = ""
    private var desktopToolActive = false
    private var activeDisplayOrigin: CGPoint = .zero
    private var activePixelImageSize: CGSize? = nil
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
        // A nonactivating panel can own keyboard focus while another app is frontmost.
        if let panel = NSApp.keyWindow as? KeyableHUDPanel {
            panel.makeFirstResponder(nil)
            panel.resignKey()
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == myPID else { return }
        NSApp.keyWindow?.resignKey()
        if let target = lastExternalApp, !target.isTerminated {
            target.activate()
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

    /// A nonactivating HUD can briefly become frontmost when the user submits
    /// an instruction. Hand control back only when AutoSky owns the focus.
    private func externalAppForDualControl() async throws -> NSRunningApplication {
        let ownPID = getpid()
        let deadline = LiveFramePump.now + 1.2
        var requestedActivation = false
        repeat {
            try Task.checkCancellation()
            if let front = NSWorkspace.shared.frontmostApplication,
               front.processIdentifier != ownPID, !front.isTerminated {
                return front
            }
            if !requestedActivation,
               NSWorkspace.shared.frontmostApplication?.processIdentifier == ownPID {
                if let panel = NSApp.keyWindow as? KeyableHUDPanel {
                    panel.makeFirstResponder(nil)
                    panel.resignKey()
                }
                if let target = lastExternalApp, !target.isTerminated {
                    target.activate()
                } else {
                    NSApp.deactivate()
                }
                requestedActivation = true
            }
            try await Task.sleep(nanoseconds: 35_000_000)
        } while LiveFramePump.now < deadline
        throw VisionFailure("暂未找到可操作的前台应用，请切回目标应用后继续")
    }

    private func cancelCurrentRun() {
        if let runTask {
            runTask.cancel()
            retiringRunTask = runTask
            self.runTask = nil
        }
    }

    /// A canceled task may still be releasing keys or awaiting LaunchServices.
    /// The new task cannot dispatch input until the previous one has returned.
    private func scheduleRun(_ operation: @escaping @MainActor () async -> Void) {
        cancelCurrentRun()
        let previous = retiringRunTask
        retiringRunTask = nil
        runTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func submitInstruction(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if ["停止","取消","停下","stop"].contains(text.lowercased()) { emergencyStop(); return }
        if text == "暂停" { pauseExecution(reason: "已暂停"); return }
        // Typed instructions always go through Pi + SSE (fast, stateful, no Realtime VAD delay).
        // Realtime is only used when the user clicks the voice/chat button.
        submitPiInstruction(text)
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
        appendLog(kind: .system, title: "已开启实时语音", detail: "请直接开口说话")
        OverlayState.shared.isSessionActive = AppConfig.shared.showOverlayAnnotations
        OverlayState.shared.statusBanner = "🎙️ 正在连接全双工语音视频流..."
        runTask?.cancel()
        status = .capturing
        routeLabel = "Realtime"
        beginWait("连接语音服务")
        scheduleRun { [weak self] in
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
        // Natural Pi / Realtime dialogue doesn't own the mouse. Only an active desktop tool does.
        if !desktopToolActive { return }
        pauseExecution(reason: "检测到物理鼠标移动，已自动交出控制权")
    }

    private func pauseExecution(reason: String) {
        isPausedFlag = true
        cancelCurrentRun()
        teardownLiveTransport()
        status = .paused
        lastAssistantMessage = reason
        OverlayState.shared.clearAnnotation()
        OverlayState.shared.statusBanner = "\(reason) · 可随时继续或补充指令"
        appendLog(kind: .system, title: "已暂停", detail: reason)
    }

    func emergencyStop(reason: String = "已紧急停止") {
        isPausedFlag = false
        cancelCurrentRun()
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
        PiHarnessClient.shared.resetConversation()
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
        routeLabel = "Pi · SSE"
        beginWait("正在理解…")
        scheduleRun { [weak self] in
            await self?.runPiHarness("继续之前的任务，先根据最新画面确认实际进度。")
        }
    }

    // MARK: - Pi Harness / native desktop tool

    private func submitPiInstruction(_ text: String) {
        if status.isActive {
            runTask?.cancel()
            if !isLiveVoiceStreaming {
                teardownLiveTransport()
            }
        }
        pendingInterjection = nil
        isPausedFlag = false
        lastAssistantMessage = ""
        stepCount = 0
        routeLabel = isLiveVoiceStreaming ? "Realtime · Pi" : "Pi · DeepSeek ×4"
        status = .thinking
        appendLog(kind: .user, title: isLiveVoiceStreaming ? "语音指令" : "你的指令", detail: text)
        beginWait("正在理解…")
        scheduleRun { [weak self] in await self?.runPiHarness(text) }
    }

    private func runPiHarness(_ text: String) async {
        let client = PiHarnessClient.shared
        let turnID = UUID().uuidString
        let config = AppConfig.shared
        var prewarmStreamTask: Task<Void, Never>?
        if PermissionsManager.shared.hasScreenRecordingPermission {
            let prewarmFPS = min(4.0, max(1.0, config.streamFPS))
            let prewarmMaxDim = max(1280, config.imageMaxDimension)
            let prewarmQuality = max(0.68, config.jpegQuality)
            let prewarmDisplayID = TrackingCapture.displayForApp(
                pid: NSWorkspace.shared.frontmostApplication?.processIdentifier
            )
            prewarmStreamTask = Task {
                try? await LiveScreenStreamService.shared.startStreaming(
                    fps: prewarmFPS,
                    maxDimension: prewarmMaxDim,
                    jpegQuality: prewarmQuality,
                    displayID: prewarmDisplayID
                )
            }
        }
        defer {
            prewarmStreamTask?.cancel()
            client.cancel(turnID: turnID)
            desktopToolActive = false
        }

        do {
            try Task.checkCancellation()
            let events = try client.begin(turnID: turnID, text: text,
                base: config.httpBaseURL, key: config.apiKey)
            for try await event in events {
                try Task.checkCancellation()
                switch event.type {
                case "model_timing":
                    break
                case "tool_request":
                    guard let callID = event.callID, let goal = event.goal, !goal.isEmpty else {
                        throw VisionFailure("Pi 返回了无效的桌面任务")
                    }
                    endWait()
                    currentGoal = goal
                    // Pi owns conversation history. The native controller keeps
                    // only evidence from this particular delegated operation.
                    historySummaries = []
                    appendLog(kind: .system, title: "开始操作电脑", detail: goal)
                    desktopToolActive = true
                    status = .capturing
                    if !PermissionsManager.shared.hasScreenRecordingPermission {
                        PermissionsManager.shared.requestScreenRecordingPermission()
                    }
                    if !PermissionsManager.shared.hasAccessibilityPermission {
                        PermissionsManager.shared.requestAccessibilityPermission()
                    }
                    await prewarmStreamTask?.value
                    prewarmStreamTask = nil
                    let result = await runHTTPResponsesLoop(delegatedGoal: goal)
                    desktopToolActive = false
                    // Preserve the number of actions actually dispatched even
                    // when an interruption ends the current operation.
                    try client.returnToolResult(turnID: turnID, callID: callID, outcome: result)
                    try Task.checkCancellation()
                    appendLog(kind: .system, title: "操作完成", detail: result.message)
                    status = .thinking
                    beginWait("正在整理回复…")
                case "complete":
                    endWait()
                    let reply = event.text ?? event.outcome?.message ?? "已处理"
                    if event.outcome?.status == .needsUser {
                        lastAssistantMessage = reply
                        status = .waitingUser(reply)
                        appendLog(kind: .system, title: "需要你确认", detail: reply)
                        OverlayState.shared.clearAnnotation()
                        if isLiveVoiceStreaming, AppConfig.shared.speakResponses {
                            omniRealtimeClient?.speakText(reply)
                        }
                    } else if event.outcome?.status == .blocked {
                        lastAssistantMessage = reply
                        status = .paused
                        appendLog(kind: .system, title: "遇到问题", detail: reply)
                        OverlayState.shared.clearAnnotation()
                        if isLiveVoiceStreaming, AppConfig.shared.speakResponses {
                            omniRealtimeClient?.speakText(reply)
                        }
                    } else {
                        finishRealtime(reply)
                    }
                    return
                case "error":
                    throw VisionFailure(event.text ?? "Pi Harness 会话发生错误")
                case "cancelled":
                    if !Task.isCancelled { pauseExecution(reason: "Pi 任务已取消") }
                    return
                default:
                    break
                }
            }
            if !Task.isCancelled { throw VisionFailure("Pi Harness 会话提前结束") }
        } catch {
            if !Task.isCancelled {
                if isLiveVoiceStreaming {
                    let errMsg = error.localizedDescription
                    lastAssistantMessage = errMsg
                    appendLog(kind: .error, title: "执行提示", detail: errMsg)
                    status = .capturing
                    OverlayState.shared.statusBanner = "🎙️ \(errMsg) · 请继续说话"
                    if AppConfig.shared.speakResponses {
                        omniRealtimeClient?.speakText(errMsg)
                    }
                } else {
                    pauseExecution(reason: error.localizedDescription)
                }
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
        var annotateCount = 0
        var executedNonAnnotateCount = 0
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
            if decision.action == .annotate {
                state.annotateCount += 1
            } else {
                state.executedNonAnnotateCount += 1
            }
            if decision.action == .click {
                if let eid = decision.elementId,
                   let node = AccessibilityTreeService.shared.element(forId: eid),
                   node.role != "Input" {
                    state.clickedNonInputInBatch = true
                }
            }
            historySummaries.append(decision.shortSummary)
            await previewAndExecute(decision, screenSize: lastKnownScreenSize, screenOrigin: activeDisplayOrigin)
            let settleMs: UInt64 = (decision.action == .openApp || decision.action == .openURL) ? 350 : 60
            try? await Task.sleep(nanoseconds: settleMs * 1_000_000)
        }
    }

    @discardableResult
    private func runHTTPResponsesLoop(delegatedGoal: String? = nil) async -> DesktopToolOutcome {
        let startingStep = stepCount
        func makeOutcome(_ outcomeStatus: DesktopToolOutcome.Status, _ message: String) -> DesktopToolOutcome {
            DesktopToolOutcome(
                status: outcomeStatus,
                message: message,
                steps: max(0, stepCount - startingStep),
                recentActions: Array(historySummaries.suffix(8))
            )
        }

        let isDelegated = (delegatedGoal != nil)
        if let delegatedGoal {
            currentGoal = delegatedGoal
            planChecklist = []
            await restoreExternalAppFocusIfNeeded()
        }

        await stopCaptureTask?.value
        guard !Task.isCancelled else { return makeOutcome(.cancelled, "操作已取消") }

        let config = AppConfig.shared
        let isChatGPTPlan = !isDelegated && (config.engineMode == .chatgptPlan)
        let baseURL = resolvedDualVisionBaseURL(from: config)
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawHTTPModel = config.httpModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = isChatGPTPlan
            ? (config.codexModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ChatGPT Plan" : config.codexModel.trimmingCharacters(in: .whitespacesAndNewlines))
            : (rawHTTPModel.isEmpty ? DeepSeekVision.model : rawHTTPModel)

        if !isChatGPTPlan {
            guard !baseURL.isEmpty, !model.isEmpty else {
                let msg = "请先在设置中填写接口地址和模型名称（如 gt-6.1-te-a）。"
                if !isDelegated {
                    status = .error(msg)
                    teardownLiveTransport()
                    OverlayState.shared.resetAll()
                    appendLog(kind: .error, title: "配置错误", detail: msg)
                }
                return makeOutcome(.blocked, msg)
            }
        }

        let isPixelModel = !isChatGPTPlan && ResponsesStreamClient.usesPixelCoordinates(for: model)
        // Always draw Set-of-Mark IDs aligned with the AX tree so the model prefers exact IDs over pixel guessing.
        LiveScreenStreamService.setDrawOverlaysOnFrames(true)

        let captureMaxDim = max(1280, config.imageMaxDimension)
        let captureQuality = max(0.68, config.jpegQuality)

        let activeDisplayID = TrackingCapture.displayForApp(
            pid: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
        let activeBounds = CGDisplayBounds(activeDisplayID)
        activeDisplayOrigin = activeBounds.origin
        lastKnownScreenSize = activeBounds.size

        status = .capturing
        do {
            try await LiveScreenStreamService.shared.startStreaming(
                fps: min(4.0, max(1.0, config.streamFPS)),
                maxDimension: captureMaxDim,
                jpegQuality: captureQuality,
                displayID: activeDisplayID
            )
            try Task.checkCancellation()
        } catch {
            if Task.isCancelled { return makeOutcome(.cancelled, "操作已取消") }
            let msg = error.localizedDescription
            if !isDelegated {
                status = .error(msg)
                teardownLiveTransport()
                OverlayState.shared.resetAll()
                appendLog(kind: .error, title: "视频流启动失败", detail: msg)
            }
            return makeOutcome(.blocked, msg)
        }

        defer {
            endWait()
            activeDisplayOrigin = .zero
            activePixelImageSize = nil
            LiveScreenStreamService.setDrawOverlaysOnFrames(true)
            let previousStop = stopCaptureTask
            stopCaptureTask = Task {
                await previousStop?.value
                await LiveScreenStreamService.shared.stopStreaming()
            }
        }

        var lastActionFinishedAt = Date.distantPast
        var isFirstRoundOfThisGoal = true
        var prematureDoneRejects = 0
        var needsSlowVerification = (config.planningEffort != .none)

        while !Task.isCancelled && !isPausedFlag {
            // DSH CUA-aligned loop: lock to the frontmost external app's single window + AX element IDs.
            status = .capturing
            let frontPID = NSWorkspace.shared.frontmostApplication.flatMap {
                $0.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : $0.processIdentifier
            } ?? lastExternalApp?.processIdentifier
            let targetWinInfo = await ScreenCaptureService.shared.targetWindowBounds(for: frontPID)
            guard !Task.isCancelled && !isPausedFlag else { return makeOutcome(.cancelled, "操作已取消") }

            let tree: String
            let frameBase64: String
            let framePixelSize: CGSize

            if let winInfo = targetWinInfo {
                let winBounds = winInfo.bounds
                activeDisplayOrigin = winBounds.origin
                lastKnownScreenSize = winBounds.size
                tree = config.useAccessibilityTree
                    ? AccessibilityTreeService.shared.captureFrontmostSummary(
                        screenSize: winBounds.size,
                        screenOrigin: winBounds.origin,
                        pixelImageSize: nil,
                        targetApp: winInfo.window.owningApplication.flatMap { NSRunningApplication(processIdentifier: $0.processID) } ?? lastExternalApp
                    )
                    : ""
                if let shot = try? await ScreenCaptureService.shared.captureWindow(
                    winInfo.window,
                    maxDimension: max(1440, captureMaxDim),
                    jpegQuality: max(0.76, captureQuality),
                    drawOverlays: config.useAccessibilityTree
                ) {
                    frameBase64 = shot.base64JPEG
                    framePixelSize = CGSize(width: shot.imageWidth, height: shot.imageHeight)
                    activeDisplayOrigin = shot.windowOrigin
                    lastKnownScreenSize = shot.screenSize
                } else if let refreshed = await ScreenCaptureService.shared.targetWindowBounds(for: frontPID, forceRefresh: true),
                          let retryShot = try? await ScreenCaptureService.shared.captureWindow(
                              refreshed.window,
                              maxDimension: max(1440, captureMaxDim),
                              jpegQuality: max(0.76, captureQuality),
                              drawOverlays: config.useAccessibilityTree
                          ) {
                    frameBase64 = retryShot.base64JPEG
                    framePixelSize = CGSize(width: retryShot.imageWidth, height: retryShot.imageHeight)
                    activeDisplayOrigin = retryShot.windowOrigin
                    lastKnownScreenSize = retryShot.screenSize
                } else if let fallbackShot = try? await ScreenCaptureService.shared.captureMainDisplay(
                    maxDimension: captureMaxDim,
                    jpegQuality: captureQuality,
                    displayID: activeDisplayID
                ) {
                    frameBase64 = fallbackShot.base64JPEG
                    framePixelSize = CGSize(width: fallbackShot.imageWidth, height: fallbackShot.imageHeight)
                    activeDisplayOrigin = fallbackShot.windowOrigin
                    lastKnownScreenSize = fallbackShot.screenSize
                } else {
                    let msg = "无法获取窗口画面"
                    if !isDelegated { pauseExecution(reason: msg) }
                    return makeOutcome(.blocked, msg)
                }
            } else {
                activeDisplayOrigin = activeBounds.origin
                lastKnownScreenSize = activeBounds.size
                tree = config.useAccessibilityTree
                    ? AccessibilityTreeService.shared.captureFrontmostSummary(
                        screenSize: activeBounds.size,
                        screenOrigin: activeBounds.origin,
                        pixelImageSize: nil,
                        targetApp: lastExternalApp
                    )
                    : ""
                let isInitialRound = (lastActionFinishedAt == .distantPast)
                let cutoff = isInitialRound ? .distantPast : Date()
                LiveScreenStreamService.shared.requestImmediateFrame()
                let frames = await LiveScreenStreamService.shared.waitForFreshFrame(
                    after: cutoff,
                    timeoutSeconds: isInitialRound ? 0.12 : 0.26
                )
                guard !Task.isCancelled && !isPausedFlag else { return makeOutcome(.cancelled, "操作已取消") }

                if let latest = frames.last, isInitialRound || latest.timestamp > cutoff {
                    frameBase64 = latest.base64JPEG
                    lastKnownScreenSize = latest.screenSize
                    framePixelSize = CGSize(width: latest.width, height: latest.height)
                } else if let shot = try? await ScreenCaptureService.shared.captureMainDisplay(
                    maxDimension: captureMaxDim,
                    jpegQuality: captureQuality,
                    displayID: activeDisplayID
                ) {
                    frameBase64 = shot.base64JPEG
                    lastKnownScreenSize = shot.screenSize
                    framePixelSize = CGSize(width: shot.imageWidth, height: shot.imageHeight)
                } else if let fallback = frames.last {
                    frameBase64 = fallback.base64JPEG
                    lastKnownScreenSize = fallback.screenSize
                    framePixelSize = CGSize(width: fallback.width, height: fallback.height)
                } else {
                    let msg = "无法获取屏幕画面"
                    if !isDelegated { pauseExecution(reason: msg) }
                    return makeOutcome(.blocked, msg)
                }
            }
            activePixelImageSize = isPixelModel ? framePixelSize : nil

            guard !Task.isCancelled && !isPausedFlag else { return makeOutcome(.cancelled, "操作已取消") }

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
                if config.planningEffort == .none {
                    prompt = "任务目标：\(currentGoal)\n不要规划清单，直接根据当前画面立即执行下一步动作。"
                } else {
                    prompt = "任务目标：\(currentGoal)\n若是多步骤或创作类任务，请先在 plan 字段拆解出完整子任务清单（[ ] 待做 / [x] 已完成）再开始执行。"
                    isSlowTriggerRound = true
                }
                isFirstRoundOfThisGoal = false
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
            beginWait("正在思考下一步…", timeoutSeconds: isChatGPTPlan ? 45 : 25)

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
                        imageSize: framePixelSize,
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

                if config.planningEffort != .none, let updatedPlan = result.plan.plan, !updatedPlan.isEmpty {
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
                let summaryText = roundState.executedSummaries.isEmpty
                    ? "查看当前画面"
                    : roundState.executedSummaries.joined(separator: " → ")
                appendLog(
                    kind: .action,
                    title: summaryText,
                    detail: thought
                )
            } catch {
                endWait()
                if Task.isCancelled { return makeOutcome(.cancelled, "操作已取消") }
                let msg = error.localizedDescription
                if !isDelegated {
                    status = .error(msg)
                    OverlayState.shared.resetAll()
                    appendLog(kind: .error, title: "连接失败", detail: msg)
                }
                return makeOutcome(.blocked, msg)
            }

            if Task.isCancelled || isPausedFlag { return makeOutcome(.cancelled, "操作已取消") }

            if roundState.hitRepeatGuard {
                let msg = "检测到重复无效动作，已自动暂停"
                if !isDelegated { pauseExecution(reason: msg) }
                return makeOutcome(.blocked, msg)
            }

            // Annotate-only batches draw directly onto the excluded overlay layer;
            // finish immediately instead of re-observing and triggering spurious screenshots/Finder checks.
            if roundState.annotateCount > 0 && roundState.executedNonAnnotateCount == 0 && roundState.terminalReply == nil {
                roundState.terminalReply = "已在屏幕上帮你画出来了"
            }

            if let reply = roundState.terminalReply {
                let unchecked = config.planningEffort == .none ? [] : planChecklist.filter { $0.hasPrefix("[ ]") || $0.hasPrefix("☐") }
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
                if !isDelegated {
                    lastAssistantMessage = reply
                    status = .idle
                    OverlayState.shared.resetAll()
                    appendLog(kind: .done, title: "任务完成", detail: reply)
                    if SpeechService.shared.isContinuousMode {
                        SpeechService.shared.speak(reply)
                    }
                }
                return makeOutcome(.completed, reply)
            }

            if let decision = roundState.askUserDecision {
                let question = decision.message ?? decision.thought
                if !isDelegated {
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
                }
                return makeOutcome(.needsUser, question)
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
        return makeOutcome(.cancelled, "操作已取消")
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
        let client = OmniRealtimeStreamClient()
        self.omniRealtimeClient = client

        client.onAudioLevel = { [weak self, weak client] level in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                let smoothed = self.liveAudioLevel * 0.42 + level * 0.58
                self.liveAudioLevel = smoothed < 0.015 ? 0 : smoothed
            }
        }

        client.onSessionReady = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                self.endWait()
                guard self.isLiveVoiceStreaming else { return }
                RealtimeAudioCaptureService.shared.onPCMChunk = { [weak client] pcmData in
                    if RealtimeAudioPlaybackService.shared.isRecentlyPlaying {
                        return
                    }
                    client?.sendAudioChunk(base64PCM16: pcmData.base64EncodedString())
                }
                do {
                    try RealtimeAudioCaptureService.shared.start()
                    self.isLiveVoiceStreaming = true
                    self.status = .capturing
                    OverlayState.shared.statusBanner = "实时语音已就绪 · 请直接说话..."
                    self.appendLog(kind: .system, title: "实时语音已就绪", detail: "请直接说话")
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
                self.cancelCurrentRun()
                self.desktopToolActive = false
                self.liveActions.cancelAll()
                RealtimeAudioPlaybackService.shared.flushForBargeIn()
                self.isUserSpeaking = true
                self.latestTranscriptFallback = ""
                self.endWait()
                self.awaitingResponse = false
                self.status = .capturing
                OverlayState.shared.statusBanner = "🎙️ 正在听你说话..."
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
                guard self.isLiveVoiceStreaming else { return }
                self.beginWait("语音重连")
                OverlayState.shared.statusBanner = "语音连接抖动，正在自动重连（第 \(attempt) 次）..."
                self.appendLog(kind: .system, title: "自动重连", detail: "正在尝试第 \(attempt) 次恢复语音连接...")
            }
        }

        client.onReconnected = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                self.endWait()
                self.status = .capturing
                OverlayState.shared.statusBanner = "🎙️ 语音连接已恢复 · 请继续说话"
                self.appendLog(kind: .system, title: "重连成功", detail: "语音连接已自动恢复")
            }
        }

        client.onSpeechStopped = { [weak self, weak client] in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                self.isUserSpeaking = false
                client.cancelActiveResponse()
                let snapshot = self.latestTranscriptFallback
                if !snapshot.isEmpty {
                    // Fallback in case the gateway omits transcription.completed
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    guard self.omniRealtimeClient === client,
                          self.isLiveVoiceStreaming,
                          !self.isUserSpeaking,
                          !self.latestTranscriptFallback.isEmpty else { return }
                    let text = self.latestTranscriptFallback
                    self.latestTranscriptFallback = ""
                    self.dispatchRealtimeTranscript(text)
                }
            }
        }

        client.onUserTranscriptDelta = { [weak self, weak client] partial in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                self.latestTranscriptFallback = partial
                OverlayState.shared.statusBanner = "🎙️ \(partial)"
                self.lastAssistantMessage = "🎙️ \(partial)"
            }
        }

        client.onUserTranscript = { [weak self, weak client] transcript in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                guard self.isLiveVoiceStreaming else { return }
                client.cancelActiveResponse()
                self.latestTranscriptFallback = ""
                self.dispatchRealtimeTranscript(transcript)
            }
        }

        client.onError = { [weak self, weak client] errMsg in
            Task { @MainActor in
                guard let self, let client, self.omniRealtimeClient === client else { return }
                if self.status.isActive {
                    self.status = .error(errMsg)
                    self.teardownLiveTransport()
                    OverlayState.shared.resetAll()
                    self.appendLog(kind: .error, title: "Realtime 语音错误", detail: errMsg)
                }
            }
        }

        do {
            try client.connect(wsBaseURL: wsURL, apiKey: apiKey, model: model, voice: true)
        } catch {
            let msg = error.localizedDescription
            status = .error(msg)
            teardownLiveTransport()
            OverlayState.shared.resetAll()
            appendLog(kind: .error, title: "Realtime 连接失败", detail: msg)
        }
    }

    private func dispatchRealtimeTranscript(_ raw: String) {
        let transcript = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { return }
        if ["停止", "停下", "取消", "停止。"].contains(transcript) {
            emergencyStop()
            return
        }
        submitPiInstruction(transcript)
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
        appendLog(kind: .done, title: "已完成", detail: message)
        if AppConfig.shared.showOverlayAnnotations {
            OverlayWindowController.shared.ensureWindow()
            OverlayState.shared.showDoodleReply(message)
        }
        currentGoal = ""
        if isLiveVoiceStreaming, let client = omniRealtimeClient {
            status = .capturing
            OverlayState.shared.statusBanner = message
            if AppConfig.shared.speakResponses {
                client.speakText(message)
            }
        } else if isLiveVoiceStreaming {
            status = .capturing
            OverlayState.shared.statusBanner = message
        } else {
            // Typed input stays silent; only live voice sessions speak replies aloud.
            status = .idle
            teardownLiveTransport()
            OverlayState.shared.endSessionKeepingDoodles()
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

    /// Fallback intent classifier for Realtime gateways (e.g. /v1/speech) that strip `session.tools`
    /// and respond in natural speech instead of tool calls / JSON.
    private func classifyRealtimeDesktopIntent(utterance: String) async -> String? {
        let config = AppConfig.shared
        let base = resolvedDualVisionBaseURL(from: config)
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !key.isEmpty else { return nil }
        let trimmedBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        let endpoint = trimmedBase.hasSuffix("/chat/completions") ? trimmedBase : "\(trimmedBase)/chat/completions"
        guard let url = URL(string: endpoint) else { return nil }

        let context = voiceMemoryTurns.suffix(6).joined(separator: "\n")
        let prompt = """
        判断用户最新这句话是否需要操作电脑（例如打开/关闭应用或网页、点击、输入、滚动、搜索、写文档、玩游戏等）。
        近期对话：
        \(context)
        最新指令：\(utterance)
        如果需要操作电脑，严格只返回 JSON：{"operate_desktop":"完整且消除指代的任务目标"}
        如果只是普通聊天或问答（无需操作电脑），严格只返回 JSON：{"chat":true}
        """

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": DeepSeekVision.model,
            "stream": false,
            "max_tokens": 128,
            "thinking": ["type": "disabled"],
            "messages": [["role": "user", "content": prompt]]
        ]
        guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = httpBody

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            return nil
        }
        return parseRealtimeDelegatedGoal(from: content)
    }

    private func parseRealtimeDelegatedGoal(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else { return nil }
        let slice = String(trimmed[start...end])
        guard let data = slice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let g = (obj["operate_desktop"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
            return g
        }
        if let g = (obj["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty,
           obj["actions"] == nil {
            return g
        }
        return nil
    }

    private func synthesizeGoal(from plan: AgentPlan) -> String {
        if !currentGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return currentGoal
        }
        if let thought = plan.thought?.trimmingCharacters(in: .whitespacesAndNewlines), !thought.isEmpty {
            return thought
        }
        return plan.actions.map { $0.shortSummary }.joined(separator: "，")
    }

    private func delegateRealtimeToDualVision(
        goal: String,
        callId: String?,
        client: OmniRealtimeStreamClient
    ) async {
        guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return }
        let cleanGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanGoal.isEmpty else { return }

        // Hand off screen stream cleanly to TrackingCapture (30 FPS) during desktop execution
        await LiveScreenStreamService.shared.stopStreaming()
        guard !Task.isCancelled, omniRealtimeClient === client else { return }

        currentGoal = cleanGoal
        historySummaries = []
        desktopToolActive = true
        status = .capturing
        appendLog(kind: .system, title: "Realtime 委派四路视觉", detail: cleanGoal)

        let result = await runDualVision(goal: cleanGoal)
        desktopToolActive = false

        guard !Task.isCancelled, omniRealtimeClient === client else { return }

        if result.status == .cancelled {
            if isLiveVoiceStreaming {
                try? await LiveScreenStreamService.shared.startStreaming(
                    fps: min(4, max(1, AppConfig.shared.streamFPS)),
                    maxDimension: min(1024, AppConfig.shared.imageMaxDimension),
                    jpegQuality: min(0.58, AppConfig.shared.jpegQuality)
                )
                status = .capturing
            }
            return
        }

        appendLog(kind: .system, title: "桌面执行回执", detail: "\(result.message)（\(result.steps) 步）")

        if isLiveVoiceStreaming {
            try? await LiveScreenStreamService.shared.startStreaming(
                fps: min(4, max(1, AppConfig.shared.streamFPS)),
                maxDimension: min(1024, AppConfig.shared.imageMaxDimension),
                jpegQuality: min(0.58, AppConfig.shared.jpegQuality)
            )
            if let latest = LiveScreenStreamService.shared.latestFrames(count: 1).last {
                lastKnownScreenSize = latest.screenSize
                client.sendVideoFrame(base64JPEG: latest.base64JPEG, captured: latest.capturedUptime)
            }
        }

        if result.status == .needsUser {
            lastAssistantMessage = result.message
            status = .waitingUser(result.message)
            OverlayState.shared.clearAnnotation()
            if let callId,
               let json = (try? JSONEncoder().encode(result)).flatMap({ String(data: $0, encoding: .utf8) }) {
                client.sendToolOutputs([(callId, json)], triggerResponse: true)
            } else {
                client.sendContextText("【桌面执行需要用户确认】\(result.message)。请用简短自然的中文向用户语音询问，不要输出 JSON。")
                client.requestVoiceReply()
            }
            return
        }

        if let callId {
            let json = (try? JSONEncoder().encode(result)).flatMap({ String(data: $0, encoding: .utf8) })
                ?? "{\"status\":\"\(result.status.rawValue)\",\"message\":\"\(result.message)\"}"
            awaitingResponse = true
            status = .thinking
            beginWait("等待 Realtime 语音汇报")
            OverlayState.shared.statusBanner = "桌面操作完成，正在语音汇报..."
            client.sendToolOutputs([(callId, json)], triggerResponse: true)
        } else if isLiveVoiceStreaming {
            awaitingResponse = true
            status = .thinking
            beginWait("等待 Realtime 语音汇报")
            OverlayState.shared.statusBanner = "桌面操作完成，正在语音汇报..."
            client.sendContextText("【桌面执行回执】状态：\(result.status.rawValue)；结果：\(result.message)；执行步数：\(result.steps)。请用简短自然的中文向用户语音汇报结果，不要输出 JSON。")
            client.requestVoiceReply()
        } else {
            finishRealtime(result.message)
        }
    }

    private func executeRealtimeToolCalls(_ calls: [RealtimeToolCall], client: OmniRealtimeStreamClient) async {
        guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return }

        for call in calls {
            guard !Task.isCancelled, omniRealtimeClient === client else { return }
            let rawData = call.argumentsJSON.data(using: .utf8) ?? Data()
            let args = (try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]) ?? [:]
            let name = call.name.lowercased()

            if name == "operate_desktop" {
                let goal = (args["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? currentGoal
                await delegateRealtimeToDualVision(goal: goal, callId: call.callId, client: client)
                return
            }

            if name == "ask_user" {
                let question = (args["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "请确认是否继续"
                client.sendToolOutputs([(call.callId, "{\"ok\":true,\"waiting_user\":true}")], triggerResponse: false)
                lastAssistantMessage = question
                status = .waitingUser(question)
                appendLog(kind: .system, title: "等待确认", detail: question)
                return
            }

            // Fallback: if the model emits a legacy low-level tool name, still delegate through runDualVision
            let mapped = decisions(from: call)
            let fallbackGoal = !currentGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? currentGoal
                : (mapped.first?.shortSummary ?? call.name)
            await delegateRealtimeToDualVision(goal: fallbackGoal, callId: call.callId, client: client)
            return
        }
    }

    private func executeRealtime(_ plan: AgentPlan, client: OmniRealtimeStreamClient) async {
        let batch = Array(plan.actions.prefix(3))
        for (index, action) in batch.enumerated() {
            guard !Task.isCancelled, omniRealtimeClient === client, status.isActive else { return }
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

    private func previewAndExecute(_ decision: AgentDecision, screenSize: CGSize, tracked: Bool = false,
                                   screenOrigin: CGPoint = .zero) async {
        let config = AppConfig.shared
        let targetPoint = decision.targetScreenPoint(screenSize: screenSize, screenOrigin: screenOrigin, pixelImageSize: activePixelImageSize)
        let endPoint = decision.endScreenPoint(screenSize: screenSize, pixelImageSize: activePixelImageSize)
        let highlightRect = decision.resolvedScreenRect(screenSize: screenSize, screenOrigin: screenOrigin)

        status = .acting(decision.shortSummary)
        if config.showOverlayAnnotations {
            let globalPt = targetPoint.map { CGPoint(x: $0.x + screenOrigin.x, y: $0.y + screenOrigin.y) }
            let globalEnd = endPoint.map { CGPoint(x: $0.x + screenOrigin.x, y: $0.y + screenOrigin.y) }
            let globalRect = highlightRect.map { $0.offsetBy(dx: screenOrigin.x, dy: screenOrigin.y) }
            OverlayWindowController.shared.ensureWindow(forGlobalPoint: globalPt ?? (globalRect.map { CGPoint(x: $0.midX, y: $0.midY) }))
            let overlayOrigin = OverlayWindowController.shared.currentQuartzOrigin
            let localPt = globalPt.map { CGPoint(x: $0.x - overlayOrigin.x, y: $0.y - overlayOrigin.y) }
            let localEnd = globalEnd.map { CGPoint(x: $0.x - overlayOrigin.x, y: $0.y - overlayOrigin.y) }
            let localRect = globalRect.map { $0.offsetBy(dx: -overlayOrigin.x, dy: -overlayOrigin.y) }
            OverlayState.shared.isSessionActive = true
            if decision.action == .annotate {
                OverlayState.shared.addAnnotation(
                    point: localPt,
                    rect: localRect,
                    label: decision.label ?? decision.message ?? decision.shortSummary
                )
            } else {
                if [.scroll, .openApp, .closeApp].contains(decision.action) {
                    OverlayState.shared.clearAnnotations()
                }
                if [.openApp, .closeApp].contains(decision.action) {
                    ScreenCaptureService.shared.invalidateWindowCache()
                }
                OverlayState.shared.showAction(
                    point: localPt,
                    endPoint: localEnd,
                    rect: localRect,
                    label: decision.shortSummary,
                    actionType: decision.action
                )
            }
            if !tracked && !config.fastMode {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
        }

        if Task.isCancelled { return }
        await executeDecision(decision, screenSize: screenSize, screenOrigin: screenOrigin)
    }

    private func recordLastPointer(_ screenPoint: CGPoint?, screenSize: CGSize) {
        guard let p = screenPoint, screenSize.width > 1, screenSize.height > 1 else { return }
        let normX = max(0, min(1000, (p.x / screenSize.width) * 1000.0))
        let normY = max(0, min(1000, (p.y / screenSize.height) * 1000.0))
        LiveScreenStreamService.setLastPointerNormPoint(CGPoint(x: normX, y: normY))
    }

    private func executeDecision(_ decision: AgentDecision, screenSize: CGSize,
                                 screenOrigin: CGPoint = .zero) async {
        let controller = InputController.shared
        func global(_ local: CGPoint) -> CGPoint {
            CGPoint(x: local.x + screenOrigin.x, y: local.y + screenOrigin.y)
        }
        let point = decision.targetScreenPoint(screenSize: screenSize, screenOrigin: screenOrigin, pixelImageSize: activePixelImageSize)
        let endPoint = decision.endScreenPoint(screenSize: screenSize, pixelImageSize: activePixelImageSize)
        let mouseOverlapPoints = [point.map(global), endPoint.map(global)].compactMap { $0 }

        let targetApp = lastExternalApp ?? NSWorkspace.shared.frontmostApplication.flatMap {
            $0.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : $0
        }

        func performAction() async {
            switch decision.action {
        case .click:
            if let p = point {
                let gp = global(p)
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(p, screenSize: screenSize)
                if !(await DSHCuaNativeClient.shared.click(at: gp, app: targetApp, button: "left", count: 1)) {
                    await controller.click(at: gp)
                }
            }
        case .doubleClick:
            if let p = point {
                let gp = global(p)
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(p, screenSize: screenSize)
                if !(await DSHCuaNativeClient.shared.click(at: gp, app: targetApp, button: "left", count: 2)) {
                    await controller.doubleClick(at: gp)
                }
            }
        case .tripleClick:
            if let p = point {
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(p, screenSize: screenSize)
                await controller.tripleClick(at: global(p))
            }
        case .rightClick:
            if let p = point {
                let gp = global(p)
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(p, screenSize: screenSize)
                if !(await DSHCuaNativeClient.shared.click(at: gp, app: targetApp, button: "right", count: 1)) {
                    await controller.rightClick(at: gp)
                }
            }
        case .middleClick:
            if let p = point {
                let gp = global(p)
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(p, screenSize: screenSize)
                if !(await DSHCuaNativeClient.shared.click(at: gp, app: targetApp, button: "middle", count: 1)) {
                    await controller.middleClick(at: gp)
                }
            }
        case .move:
            if let p = point {
                recordLastPointer(p, screenSize: screenSize)
                controller.move(to: global(p))
            }
        case .drag:
            if let start = point, let end = decision.endScreenPoint(screenSize: screenSize, pixelImageSize: activePixelImageSize) {
                let gs = global(start)
                let ge = global(end)
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(end, screenSize: screenSize)
                if !(await DSHCuaNativeClient.shared.drag(from: gs, to: ge, app: targetApp)) {
                    await controller.drag(from: gs, to: ge)
                }
            }
        case .type:
            if let p = point {
                let gp = global(p)
                await restoreExternalAppFocusIfNeeded()
                recordLastPointer(p, screenSize: screenSize)
                if !(await DSHCuaNativeClient.shared.click(at: gp, app: targetApp, button: "left", count: 1)) {
                    await controller.click(at: gp)
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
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
            let gp = global(scrollPoint)
            await restoreExternalAppFocusIfNeeded()
            if !(await DSHCuaNativeClient.shared.scroll(at: gp, deltaY: decision.deltaY ?? -8, app: targetApp)) {
                await controller.scroll(at: gp, deltaY: decision.deltaY ?? -8)
            }
        case .openApp, .openURL:
            do {
                _ = try await performNativeLaunch(decision)
            } catch {
                if !Task.isCancelled {
                    appendLog(kind: .error, title: "打开失败", detail: error.localizedDescription)
                }
            }
        case .closeApp:
            if let appName = (decision.text ?? decision.label)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !appName.isEmpty {
                await closeNativeApp(named: appName)
            }
        case .annotate:
            try? await Task.sleep(nanoseconds: 180_000_000)
        case .wait, .done, .askUser:
            break
        }
        }

        if [.click, .doubleClick, .tripleClick, .rightClick, .middleClick, .move, .drag, .type, .scroll].contains(decision.action) {
            await InputController.withClickThroughOwnWindows(overlappingPoints: mouseOverlapPoints) {
                await performAction()
            }
        } else {
            await performAction()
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
        let query = normalizedAppQuery(rawName)
        let lower = query.lowercased()
        if lower == "finder" || rawName.trimmingCharacters(in: .whitespacesAndNewlines) == "访达" {
            if let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
                return finderURL
            }
        }
        let apps = InstalledAppCatalog.load()
        if let exact = InstalledAppCatalog.exact(query, in: apps)
            ?? InstalledAppCatalog.exact(rawName, in: apps) { return exact.url }
        // Fuzzy names are only accepted if they map to exactly one installed
        // application. Never take the first unrelated substring match.
        let needle = query.lowercased()
        guard needle.count >= 3 else { return nil }
        let matches = apps.filter { app in
            app.names.contains { $0.lowercased().contains(needle) }
        }
        return matches.count == 1 ? matches[0].url : nil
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

    private struct NativeLaunchReceipt {
        let appName: String
        let pid: pid_t
        let confirmedAt: Double
    }

    private static let browserBundles: [(String, String, String)] = [
        ("Google Chrome", "com.google.Chrome", #"(?i)\bchrome\b|谷歌浏览器"#),
        ("Safari", "com.apple.Safari", #"(?i)\bsafari\b"#),
        ("Firefox", "org.mozilla.firefox", #"(?i)\bfirefox\b|火狐"#),
        ("Microsoft Edge", "com.microsoft.edgemac", #"(?i)\bedge\b"#),
        ("Arc", "company.thebrowser.Browser", #"(?i)\barc\b"#),
        ("Brave Browser", "com.brave.Browser", #"(?i)\bbrave\b"#),
    ]

    private func requestedBrowser(in text: String) -> String? {
        let matches = Self.browserBundles.filter {
            text.range(of: $0.2, options: .regularExpression) != nil
        }
        return matches.count == 1 ? matches[0].1 : nil
    }

    /// LaunchServices completion is followed by foreground confirmation.
    /// A dispatched open request without its intended foreground app isn't success.
    private func performNativeLaunch(_ decision: AgentDecision, scope: AppTaskScope? = nil) async throws -> NativeLaunchReceipt {
        try Task.checkCancellation()
        guard let target = (decision.text ?? decision.label)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !target.isEmpty else { throw VisionFailure("缺少打开目标") }

        let workspace = NSWorkspace.shared
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.hidesOthers = false
        let running: NSRunningApplication
        if decision.action == .openApp {
            let appURL: URL
            if let scope {
                guard scope.app.matchesName(target) else {
                    throw VisionFailure("任务指定的是 \(scope.app.displayName)，不能打开 \(target)")
                }
                appURL = scope.app.url
            } else {
                guard let resolved = resolveInstalledAppURL(named: target) else {
                    throw VisionFailure("未找到唯一匹配的应用：\(target)")
                }
                appURL = resolved
            }
            running = try await workspace.openApplication(at: appURL, configuration: cfg)
        } else {
            let normalized = target.contains("://") ? target : "https://\(target)"
            guard let url = URL(string: normalized), let scheme = url.scheme?.lowercased(),
                  !scheme.isEmpty else { throw VisionFailure("网址格式无效") }
            let webURL = ["http", "https"].contains(scheme)
            if webURL && url.host == nil { throw VisionFailure("网址格式无效") }

            // An explicit browser in the action or user task takes precedence
            // over the current foreground or the system default for browser URLs.
            let browserID: String?
            if webURL || scheme == "file" {
                browserID = requestedBrowser(in: "\(decision.label ?? "") \(decision.thought)")
                    ?? requestedBrowser(in: currentGoal)
                    ?? (webURL ? workspace.frontmostApplication?.bundleIdentifier.flatMap { id in
                        Self.browserBundles.contains(where: { $0.1 == id }) ? id : nil
                    } : nil)
            } else {
                browserID = nil
            }
            let appURL: URL?
            if let browserID {
                guard let installed = workspace.urlForApplication(withBundleIdentifier: browserID) else {
                    throw VisionFailure("指定浏览器未安装")
                }
                appURL = installed
            } else {
                appURL = workspace.urlForApplication(toOpen: url)
            }
            guard let appURL else { throw VisionFailure("未找到可打开网址的应用") }
            if let scope, Bundle(url: appURL)?.bundleIdentifier != scope.app.bundleID {
                throw VisionFailure("任务要求在 \(scope.app.displayName) 内操作，此网址会打开其他应用")
            }
            running = try await workspace.open([url], withApplicationAt: appURL, configuration: cfg)
        }

        try Task.checkCancellation()
        let pid = running.processIdentifier
        let name = running.localizedName ?? target
        guard pid != getpid(), !running.isTerminated else { throw VisionFailure("打开目标已退出") }
        if workspace.frontmostApplication?.processIdentifier != pid {
            running.unhide()
            running.activate()
        }
        let deadline = LiveFramePump.now + 2.5
        repeat {
            try Task.checkCancellation()
            if workspace.frontmostApplication?.processIdentifier == pid, !running.isTerminated {
                lastExternalApp = running
                return NativeLaunchReceipt(appName: name, pid: pid, confirmedAt: LiveFramePump.now)
            }
            if running.isTerminated { break }
            try await Task.sleep(nanoseconds: 30_000_000)
        } while LiveFramePump.now < deadline
        throw VisionFailure("打开请求已返回，但未能确认 \(name) 成为前台应用")
    }

    private func appendLog(kind: AgentStepLog.Kind, title: String, detail: String) {
        logs.append(AgentStepLog(stepIndex: stepCount, kind: kind, title: title, detail: detail))
        if logs.count > 80 {
            logs.removeFirst(logs.count - 80)
        }
    }
}

extension SkydiveAgentEngine {
  private func resolveProgramPoint(_ resolution: AccessibilityTreeService.Resolution,
    id: Int, binding: AXObservation, reference: TrackingFrame, latest: TrackingFrame) -> CGPoint? {
    guard let point = resolution.point else { return nil }
    if !resolution.visualCheck { return point }
    guard let node = binding.nodes.first(where: { $0.id == id }),
          LocalTracker.changedFraction(reference, latest) < 0.08,
          let tracked = LocalTracker.follow(CGPoint(x: node.normX, y: node.normY),
            from: reference, through: [latest]),
          abs(tracked.x - point.x) <= 8, abs(tracked.y - point.y) <= 8
    else { return nil }
    return point
  }

  private func resolvedDualVisionBaseURL(from config: AppConfig) -> String {
    let http = config.httpBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    if !http.isEmpty { return http }
    if let ws = URL(string: config.realtimeWSURL.trimmingCharacters(in: .whitespacesAndNewlines)),
       let host = ws.host {
      let scheme = (ws.scheme == "wss") ? "https" : "http"
      let portPart = ws.port.map { ":\($0)" } ?? ""
      return "\(scheme)://\(host)\(portPart)/v1"
    }
    return ""
  }

  private func runDualVision(goal: String) async -> DesktopToolOutcome {
    let startingStep = stepCount
    func outcome(_ status: DesktopToolOutcome.Status, _ message: String) -> DesktopToolOutcome {
      DesktopToolOutcome(status: status, message: message,
        steps: max(0, stepCount - startingStep), recentActions: Array(historySummaries.suffix(8)))
    }
    let config = AppConfig.shared
    var activeCapture = TrackingCapture()
    await stopCaptureTask?.value
    guard !Task.isCancelled else { return outcome(.cancelled, "操作已取消") }
    defer {
      let finalCapture = activeCapture
      Task { await finalCapture.stop() }
    }

    do {
      let client = try DeepSeekVision(base: resolvedDualVisionBaseURL(from: config), key: config.apiKey)
      defer { client.close() }
      let rules = TaskRules(goal)
      let scope = rules.mode == .general
        ? AppTaskScope.infer(goal, apps: InstalledAppCatalog.load()) : nil
      // An explicit target app takes precedence over whichever unrelated app
      // happened to be foreground when the user opened AutoSky.
      if scope == nil {
        await restoreExternalAppFocusIfNeeded()
        _ = try await externalAppForDualControl()
      } else if NSApp.keyWindow is KeyableHUDPanel {
        NSApp.keyWindow?.makeFirstResponder(nil)
        NSApp.keyWindow?.resignKey()
      }
      let arrows = try rules.mode == .arrows ? ArrowTarget() : nil
      let fast = config.fastMode
      if let scope {
        appendLog(kind: .system, title: "任务应用已绑定", detail: "\(scope.app.displayName) · \(scope.feature)")
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != scope.app.bundleID {
          let target = AgentDecision(action: .openApp, text: scope.app.bundleID)
          status = .acting("打开 \(scope.app.displayName)")
          let receipt = try await performNativeLaunch(target, scope: scope)
          try Task.checkCancellation()
          stepCount += 1
          historySummaries.append("系统已确认 \(receipt.appName) 成为前台，目标功能仍为 \(scope.feature)")
          appendLog(kind: .action, title: "第 \(stepCount) 步 · 打开 \(scope.app.displayName)",
            detail: "系统前台确认")
        }
        if scope.feature == "打开应用" {
          return outcome(.completed, "已打开 \(scope.app.displayName)")
        }
      }
      activeCapture = TrackingCapture(displayID: TrackingCapture.displayForApp(
        pid: NSWorkspace.shared.frontmostApplication?.processIdentifier))
      try await activeCapture.start(maxDimension: config.imageMaxDimension)
      var screenBounds = activeCapture.bounds
      lastKnownScreenSize = screenBounds.size
      appendLog(kind: .system, title: "目标显示器", detail: "\(Int(screenBounds.width))×\(Int(screenBounds.height)) · 原点 (\(Int(screenBounds.minX)), \(Int(screenBounds.minY)))")
      var readyFrame: TrackingFrame?
      var pending: [AgentDecision] = []
      var binding: AXObservation?
      var bindingFrame: TrackingFrame?
      var recovery = RepeatRecovery()
      var feedback = ActionFeedback()
      var correction = ""
      var misses = 0
      var lastSent: Double?
      var planNumber = 0
      var verifyReason = ""
      var useCoordinatesNext = false
      var lastObservedPID: pid_t?
      var captureRecoveries = 0
      var scopedRejections = 0
      var needsCaptureRestart = false
      appendLog(kind: .system, title: "通用实时控制", detail: "持续观察、并发规划、控件身份验证、逐步执行")
      appendLog(kind: .system, title: "任务约束", detail: rules.instructions)
      if let arrows { appendLog(kind: .system, title: "方向键目标", detail: arrows.name) }

      while !Task.isCancelled {
        let hadExternalFocus = NSWorkspace.shared.frontmostApplication.map {
          $0.processIdentifier != getpid()
        } ?? false
        let app = try await externalAppForDualControl()
        let pid = app.processIdentifier
        if let scope, app.bundleIdentifier != scope.app.bundleID {
          throw VisionFailure("任务目标为 \(scope.app.displayName)，但前台已切换至 \(app.localizedName ?? "其他应用")，已暂停以避免误操作")
        }
        if !hadExternalFocus || (lastObservedPID != nil && lastObservedPID != pid) {
          pending.removeAll()
          binding = nil
          bindingFrame = nil
          readyFrame = nil
          correction = "\n前台焦点已恢复或发生切换，依据当前画面重新规划，旧动作不再执行。"
          appendLog(kind: .system, title: "焦点已更新", detail: app.localizedName ?? "目标应用")
        }
        lastObservedPID = pid

        let targetDisplay = TrackingCapture.displayForApp(pid: pid)
        if needsCaptureRestart || activeCapture.hasStopped ||
           activeCapture.displayID != targetDisplay || activeCapture.bounds != screenBounds {
          // Display reconfiguration and an interrupted capture invalidate all
          // prior coordinates, but do not invalidate the user's task.
          guard captureRecoveries < 3 else {
            throw VisionFailure("屏幕采集连续恢复失败，请检查录屏权限或显示器连接")
          }
          captureRecoveries += 1
          appendLog(kind: .system, title: "恢复屏幕采集",
            detail: activeCapture.hasStopped ? "采集流中断，重新连接" : "重新获取主显示器画面")
          pending.removeAll()
          binding = nil
          bindingFrame = nil
          readyFrame = nil
          correction = "\n屏幕采集已重新建立，请按新画面判断，勿沿用旧坐标。"
          await activeCapture.stop()
          try Task.checkCancellation()
          activeCapture = TrackingCapture(displayID: targetDisplay)
          do {
            try await activeCapture.start(maxDimension: config.imageMaxDimension)
          } catch {
            try Task.checkCancellation()
            needsCaptureRestart = true
            appendLog(kind: .system, title: "屏幕采集重连失败", detail: error.localizedDescription)
            try await Task.sleep(nanoseconds: 200_000_000)
            continue
          }
          screenBounds = activeCapture.bounds
          lastKnownScreenSize = screenBounds.size
          needsCaptureRestart = false
        }
        let capture = activeCapture
        let size = screenBounds.size
        let origin = screenBounds.origin
        func global(_ local: CGPoint) -> CGPoint {
          CGPoint(x: local.x + origin.x, y: local.y + origin.y)
        }
        let first: TrackingFrame
        do {
          if let readyFrame, LiveFramePump.now - readyFrame.time < 0.3 {
            first = capture.since(readyFrame.time).last ?? readyFrame
          } else {
            first = try await capture.fresh(after: 0, maxAge: 0.20)
          }
        } catch {
          try Task.checkCancellation()
          needsCaptureRestart = true
          continue
        }
        captureRecoveries = 0
        readyFrame = nil
        try Task.checkCancellation()

        // One continuation is consumed only after its original native control has
        // been revalidated. No new model request is needed for that step.
        var hit: TrackedAction?
        var raw: AgentDecision?
        var source = "本地执行"
        if let next = pending.first, let binding, let bindingFrame, let id = next.elementId,
           binding.pid == pid {
          let resolved = await Task.detached(priority: .userInitiated) {
            AccessibilityTreeService.shared.resolve(id, in: binding, screenSize: size, screenOrigin: origin, action: next.action)
          }.value
          try Task.checkCancellation()
          let latest = capture.since(first.time).last ?? first
          if let point = resolveProgramPoint(resolved, id: id, binding: binding,
              reference: bindingFrame, latest: latest) {
            pending.removeFirst()
            raw = next
            hit = TrackedAction(decision: ActionProgram.resolved(next, at: point),
              frame: latest, sourceTime: first.time, lane: -1)
          } else {
            verifyReason = resolved.reason
          }
        }
        if hit == nil {
          if !pending.isEmpty {
            appendLog(kind: .system, title: "重新规划", detail: "后续控件已改变、被遮挡或窗口切换")
            correction = "\n上一段执行到界面发生变化，剩余动作未执行，请依据最新画面重新规划。"
          }
          pending.removeAll()
          binding = nil
          bindingFrame = nil
          status = .thinking
          beginWait("DeepSeek 四路规划")
          // AX traversal is independent of frame capture and stays off the UI
          // actor. IDs are immutable for this request, not the shared overlay cache.
          let observation: AXObservation?
          if config.useAccessibilityTree && rules.mode == .general && !useCoordinatesNext {
            observation = await Task.detached(priority: .userInitiated) {
              AccessibilityTreeService.shared.captureFrontmostObservation(
                screenSize: size, screenOrigin: origin, targetApp: app, maxElements: 48)
            }.value
          } else {
            observation = nil
          }
          try Task.checkCancellation()
          useCoordinatesNext = false
          let observed = capture.since(first.time).last ?? first
          let outcome = feedback.observation(observed, compact: rules.mode == .arrows, includeBefore: !fast)
          let targetContext = scope.map { "\n" + $0.context + "\n仅打开应用不代表应用内功能已完成。无法进入目标功能时说明实际障碍，不得寻找系统同名应用。" } ?? ""
          let taskPrompt = "用户任务：\(goal)" + targetContext +
            "\n当前前台：\(app.localizedName ?? "未知")（\(app.bundleIdentifier ?? "未知")）\n近期已派发动作：\(historySummaries.suffix(8).joined(separator: " → "))\n控件参考：\(observation?.summary ?? "")"
            + recovery.feedback(for: observed) + outcome.note + correction
          let allowedProgram = fast && observation?.window != nil && !(observation?.nodes.isEmpty ?? true)
          let result: TrackedAction?
          do {
            result = try await VisionRace.choose(
              first: observed, next: { capture.since($0).last },
              infer: { frame in
                try await client.decideProgram(frame, prompt: taskPrompt, rules: rules,
                  before: outcome.before, compact: fast, allowProgram: allowedProgram)
              },
              validate: { program, frame, lane in
                guard let d = program.actions.first, rules.permits(d),
                  LiveFramePump.now - frame.time < 5
                else { return nil }
                let frames = capture.since(frame.time)
                if let id = d.elementId {
                  guard let observation, observation.pid == pid,
                    ActionProgram.canContinue(d),
                    observation.nodes.contains(where: { $0.id == id })
                  else { return nil }
                  // Re-resolve this ID at dispatch. Don't track stale coordinates.
                  return TrackedAction(decision: d, frame: frames.last ?? frame,
                    sourceTime: frame.time, lane: lane, program: program)
                }
                guard let verified = TrackedAction.verify(d, source: frame, frames: frames,
                  lane: lane, rules: rules) else { return nil }
                return TrackedAction(decision: verified.decision, frame: verified.frame,
                  sourceTime: verified.sourceTime, lane: lane, program: program)
              })
          } catch let denied as RuleViolation {
            endWait()
            correction = "\n上一提案 \(denied.action) 违反用户约束，未执行。请使用允许的操作。"
            misses += 1
            appendLog(kind: .system, title: "拦截越界动作", detail: correction)
            if misses >= 5 { throw VisionFailure("连续提案违反任务约束，已暂停") }
            continue
          }
          try Task.checkCancellation()
          endWait()
          if capture.hasStopped || capture.displayID != TrackingCapture.displayForApp(pid: pid) || capture.bounds != screenBounds ||
             NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            readyFrame = nil
            continue
          }
          guard let result else {
            misses += 1
            appendLog(kind: .system, title: "重新观察", detail: "规划未通过最新画面验证")
            if misses >= 5 { throw VisionFailure("连续无法定位有效动作，已暂停") }
            continue
          }
          planNumber += 1
          source = "规划 \(planNumber) · 第\(result.lane + 1)路"
          raw = result.program?.actions.first ?? result.decision
          if let id = raw?.elementId, let observation {
            let action = raw?.action ?? .click
            let resolved = await Task.detached(priority: .userInitiated) {
              AccessibilityTreeService.shared.resolve(id, in: observation, screenSize: size, screenOrigin: origin, action: action)
            }.value
            try Task.checkCancellation()
            let latest = capture.since(result.frame.time).last ?? result.frame
            if let point = resolveProgramPoint(resolved, id: id, binding: observation,
                reference: observed, latest: latest), let raw {
              binding = observation
              bindingFrame = observed
              pending = Array(result.program?.actions.dropFirst() ?? [])
              hit = TrackedAction(decision: ActionProgram.resolved(raw, at: point),
                frame: latest, sourceTime: result.sourceTime, lane: result.lane)
            } else {
              verifyReason = resolved.reason
              useCoordinatesNext = true
            }
          } else {
            // Only the selected coordinate proposal may request a fallback shot.
            // Other lanes validate against the continuously buffered screen.
            if LiveFramePump.now - result.frame.time > 0.20 {
              do {
                _ = try await capture.fresh(after: 0, maxAge: 0.20)
              } catch {
                try Task.checkCancellation()
                needsCaptureRestart = true
                continue
              }
            }
            hit = await result.catchUp(capture, rules: rules)
          }
          if let hit {
            let ms = Int((LiveFramePump.now - hit.sourceTime) * 1000)
            appendLog(kind: .thinking, title: "\(source) · \(ms) ms",
              detail: "可执行 \(pending.count + 1) 步，逐步验证")
          }
        }

        try Task.checkCancellation()
        if capture.displayID != TrackingCapture.displayForApp(pid: pid) || capture.bounds != screenBounds || capture.hasStopped ||
           NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
          pending.removeAll()
          binding = nil
          bindingFrame = nil
          readyFrame = nil
          appendLog(kind: .system, title: "重新观察", detail: "屏幕或焦点已切换，旧动作未派发")
          continue
        }
        guard let hit, let raw, rules.permits(raw), rules.permits(hit.decision),
              raw.elementId != nil || LiveFramePump.now - hit.frame.time < 0.55
        else {
          pending.removeAll()
          binding = nil
          misses += 1
          correction = "\n上次动作执行前目标已改变，未派发。"
          appendLog(kind: .system, title: "重新观察", detail: verifyReason.isEmpty ? "目标身份或最新画面无法确认" : verifyReason)
          if misses >= 5 { throw VisionFailure("连续无法复核目标，已暂停") }
          continue
        }
        misses = 0
        correction = ""
        verifyReason = ""
        let d = hit.decision
        if let scope {
          let keys = Set((d.keys ?? []).map(KeyName.canonical))
          let command = !keys.isDisjoint(with: ["cmd", "command", "meta", "super"])
          let leavesApp = d.action == .closeApp ||
            (d.action == .openApp && !scope.app.matchesName(d.text ?? d.label ?? "")) ||
            (d.action == .hotkey && command && !keys.isDisjoint(with: ["tab", "space", "q"]))
          if leavesApp {
            pending.removeAll()
            binding = nil
            bindingFrame = nil
            correction = "\n拦截越界动作：当前任务只能在 \(scope.app.displayName) 内完成 \(scope.feature)。"
            appendLog(kind: .system, title: "拦截非目标应用动作", detail: d.shortSummary)
            scopedRejections += 1
            if scopedRejections >= 5 {
              throw VisionFailure("连续提案偏离指定应用 \(scope.app.displayName)，已暂停")
            }
            continue
          }
          if raw.elementId == nil, [.click, .doubleClick, .rightClick, .type, .drag, .scroll].contains(d.action),
             let point = d.targetScreenPoint(screenSize: size) {
            let targetPoint = global(point)
            let endPoint = d.endScreenPoint(screenSize: size).map(global)
            let belongs = await Task.detached(priority: .userInitiated) {
              let service = AccessibilityTreeService.shared
              return service.pointBelongsToApp(targetPoint, pid: pid)
                && (endPoint.map { service.pointBelongsToApp($0, pid: pid) } ?? true)
            }.value
            try Task.checkCancellation()
            if !belongs || NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
              pending.removeAll()
              binding = nil
              bindingFrame = nil
              correction = "\n坐标不属于目标应用窗口，请重新定位 \(scope.app.displayName) 内控件。"
              appendLog(kind: .system, title: "拦截窗口外动作", detail: d.shortSummary)
              scopedRejections += 1
              if scopedRejections >= 5 {
                throw VisionFailure("连续无法定位 \(scope.app.displayName) 内控件，已暂停")
              }
              continue
            }
          }
        }
        if rules.keepWindows, [.click, .doubleClick, .tripleClick, .rightClick, .middleClick, .type].contains(d.action),
          let point = d.targetScreenPoint(screenSize: size),
          AccessibilityTreeService.shared.isCloseControl(at: global(point))
        {
          throw VisionFailure("已按任务要求拦截关闭控件")
        }

        switch d.action {
        case .done:
          return outcome(.completed, d.message ?? "已完成")
        case .askUser:
          let question = d.message ?? "需要用户提供下一步所需信息"
          return outcome(.needsUser, question)
        case .wait:
          pending.removeAll()
          status = .acting("等待界面响应")
          // A visual change can end the wait early. Do not count waiting as input.
          let deadline = LiveFramePump.now + min(3, max(0.1, d.duration ?? 0.3))
          while LiveFramePump.now < deadline {
            try Task.checkCancellation()
            if let f = capture.since(hit.frame.time).last,
               LocalTracker.changedFraction(hit.frame, f) > 0.0005 {
              readyFrame = f
              break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
          }
          continue
        default:
          break
        }

        if let delay = try recovery.delay(for: d, frame: hit.frame) {
          pending.removeAll()
          status = .acting("等待界面响应")
          appendLog(kind: .system, title: "跳过重复动作", detail: "重新观察后调整策略")
          try await Task.sleep(nanoseconds: delay == 0 ? 250_000_000 : delay)
          continue
        }
        try Task.checkCancellation()
        var sent = LiveFramePump.now
        var launch: NativeLaunchReceipt?
        if d.action == .openApp || d.action == .openURL {
          pending.removeAll()
          binding = nil
          bindingFrame = nil
          status = .acting(d.shortSummary)
          do {
            launch = try await performNativeLaunch(d, scope: scope)
          } catch {
            try Task.checkCancellation()
            correction = "\n打开失败：\(error.localizedDescription)。请根据实际结果调整方案。"
            appendLog(kind: .error, title: "打开失败", detail: error.localizedDescription)
            readyFrame = nil
            // A failed or unconfirmed launch must never be counted as a completed step.
            historySummaries.append("打开未确认：\(d.shortSummary)")
            if historySummaries.count > 32 { historySummaries.removeFirst(historySummaries.count - 32) }
            continue
          }
        } else if let arrows, d.action == .hotkey, let keys = d.keys {
          status = .acting(d.shortSummary)
          sent = try await arrows.send(keys)
        } else {
          await previewAndExecute(d, screenSize: size, tracked: true, screenOrigin: origin)
        }
        try Task.checkCancellation()
        stepCount += 1
        scopedRejections = 0
        feedback.dispatched(d, before: hit.frame)
        if let launch {
          historySummaries.append(d.shortSummary + "；前台已确认 " + launch.appName)
        } else {
          historySummaries.append(d.shortSummary)
        }
        if historySummaries.count > 32 { historySummaries.removeFirst(historySummaries.count - 32) }
        var detail = "\(source) · 观察至派发 \(Int((sent-hit.sourceTime)*1000)) ms"
        if let lastSent { detail += " · 派发间隔 \(Int((sent-lastSent)*1000)) ms" }
        lastSent = sent
        if let launch {
          detail += " · 前台已确认 \(launch.appName)"
        }
        appendLog(kind: .action, title: "第 \(stepCount) 步 · \(d.shortSummary)", detail: detail)

        let nextFrame: TrackingFrame
        do {
          if let launch {
            nextFrame = try await capture.afterLaunch(hit.frame, confirmedAt: launch.confirmedAt)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == launch.pid {
              lastObservedPID = launch.pid
              correction = "\n系统已确认 \(launch.appName) 成为前台。打开请求已被系统接收，请按当前画面核实页面加载或窗口内容，必要时等待，避免重复打开。"
            } else {
              correction = "\n打开后前台再次发生变化，请根据最新窗口判断。"
            }
          } else {
            nextFrame = try await capture.afterAction(hit.frame, sent: sent, action: d)
          }
        } catch {
          try Task.checkCancellation()
          // The action has already been dispatched and recorded. Only its
          // observation is missing; do not replay the old plan after recovery.
          needsCaptureRestart = true
          pending.removeAll()
          binding = nil
          bindingFrame = nil
          readyFrame = nil
          continue
        }
        readyFrame = nextFrame
        // A continuation must see an effect from its predecessor and the same
        // app. If not, semantic re-planning takes over from the live observation.
        if !pending.isEmpty &&
          (NSWorkspace.shared.frontmostApplication?.processIdentifier != pid ||
           (LocalTracker.changedFraction(hit.frame, nextFrame) < 0.0005 &&
            !LocalTracker.targetChanged(hit.frame, nextFrame, action: d))) {
          pending.removeAll()
          binding = nil
          correction = "\n上一动作效果未确认，已放弃后续动作，请重新观察。"
        }
        if !fast {
          try await Task.sleep(nanoseconds: UInt64(min(2, max(0, config.stepDelaySeconds)) * 1e9))
        }
      }
    } catch {
      if Task.isCancelled { return outcome(.cancelled, "用户取消了本次桌面操作") }
      endWait()
      return outcome(.blocked, error.localizedDescription)
    }
    return outcome(.cancelled, "用户取消了本次桌面操作")
  }
}
