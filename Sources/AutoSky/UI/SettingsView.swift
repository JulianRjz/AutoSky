import SwiftUI

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var showAPIKey: Bool = false
    @Published var isTesting: Bool = false
    @Published var testResult: String? = nil
    @Published var testSucceeded: Bool = false
    @Published var codexStatus: CodexLoginStatus = .unchecked
}

struct SettingsView: View {
    @ObservedObject var config = AppConfig.shared
    @ObservedObject var permissions = PermissionsManager.shared
    @StateObject private var vm = SettingsViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                streamModeSection
                modelConfigSection
                behaviorSection
                permissionsSection
                shortcutsSection
            }
            .padding(20)
        }
        .frame(width: 560, height: 640)
        .onAppear {
            permissions.startMonitoring()
            if vm.codexStatus == .unchecked {
                refreshCodexStatus()
            }
        }
        .onDisappear {
            permissions.stopMonitoring()
        }
    }

    private var headerSection: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [.cyan, .blue],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 42, height: 42)
                Image(systemName: "sparkles")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("AutoSky 设置")
                    .font(.system(size: 18, weight: .bold))
                Text("Qwen Omni Realtime · 实时桌面操控")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
    }

    private var streamModeSection: some View {
        GroupBox(label: Label("执行引擎模式（SCStream Live Pipeline）", systemImage: "video.fill")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("模式", selection: $config.engineMode) {
                    ForEach(TransportEngineMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                if config.engineMode == .httpResponses {
                    HStack {
                        Text("Base URL")
                            .frame(width: 90, alignment: .leading)
                        TextField("https://api.openai.com/v1", text: $config.httpBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("视觉模型")
                            .frame(width: 90, alignment: .leading)
                        TextField("gpt-4.1", text: $config.httpModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("接口协议")
                            .frame(width: 90, alignment: .leading)
                        Picker("", selection: $config.httpAPIProtocol) {
                            ForEach(HTTPAPIProtocol.allCases) { proto in
                                Text(proto.label).tag(proto)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    Text("支持 /v1/responses 与 /v1/chat/completions 双协议 SSE 边吐边执行（自动识别或手动指定）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if config.engineMode == .chatgptPlan {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: vm.codexStatus.isUsable ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundColor(vm.codexStatus.isUsable ? .green : .orange)
                            Text(vm.codexStatus.summary)
                                .font(.caption)
                                .foregroundColor(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("重新检测") { refreshCodexStatus() }
                                .controlSize(.small)
                        }
                        HStack {
                            Text("指定模型")
                                .frame(width: 90, alignment: .leading)
                            TextField("留空使用 ChatGPT 订阅默认模型", text: $config.codexModel)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Text("推理档位")
                                .frame(width: 90, alignment: .leading)
                            Picker("", selection: $config.codexEffort) {
                                Text("low（推荐·快）").tag("low")
                                Text("none（极速）").tag("none")
                                Text("medium（稳）").tag("medium")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        Text("直接复用本机已登录的 Codex CLI（codex login）走 ChatGPT 订阅额度，无需 API Key；已锁定只读沙箱并禁用 shell/MCP/联网工具。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Group {
                        HStack {
                            Text("WS 地址")
                                .frame(width: 90, alignment: .leading)
                            TextField("wss://dashscope.aliyuncs.com/api-ws/v1/realtime", text: $config.realtimeWSURL)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack {
                            Text("Realtime 模型")
                                .frame(width: 90, alignment: .leading)
                            TextField("qwen-omni-turbo-realtime", text: $config.realtimeModel)
                                .textFieldStyle(.roundedBorder)
                        }
                        Text("文字和语音均由 Qwen Omni Realtime 规划。文字任务不启用麦克风。请优先使用可信的 wss:// 地址。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                HStack {
                    Text(String(format: "视频流采集帧率：%.1f FPS", config.streamFPS))
                    Spacer()
                    Slider(value: $config.streamFPS, in: 0.5...4.0, step: 0.5)
                        .frame(width: 200)
                }

                Toggle("物理鼠标移动自动让权（你一动鼠标，AI 立刻暂停交权）", isOn: $config.mouseOverrideEnabled)
            }
            .padding(10)
        }
    }

    private var modelConfigSection: some View {
        GroupBox(label: Label(config.engineMode == .chatgptPlan ? "连接测试（免 API Key）" : "凭证与连接测试", systemImage: "cpu")) {
            VStack(alignment: .leading, spacing: 12) {
                if config.engineMode != .chatgptPlan {
                    HStack {
                        Text("API Key")
                            .frame(width: 90, alignment: .leading)
                        Group {
                            if vm.showAPIKey {
                                TextField("sk-...", text: $config.apiKey)
                            } else {
                                SecureField("sk-...", text: $config.apiKey)
                            }
                        }
                        .textFieldStyle(.roundedBorder)

                        Button(action: { vm.showAPIKey.toggle() }) {
                            Image(systemName: vm.showAPIKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                HStack {
                    Button(action: runConnectionTest) {
                        if vm.isTesting {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.horizontal, 6)
                        } else {
                            Text("测试模型连接")
                        }
                    }
                    .disabled(vm.isTesting)

                    Spacer()

                    if let result = vm.testResult, !result.isEmpty {
                        Button("复制结果") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(result, forType: .string)
                        }
                        .controlSize(.small)
                    }
                }

                if let result = vm.testResult {
                    ScrollView {
                        Text(result)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(vm.testSucceeded ? .green : .red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .frame(maxHeight: 160)
                    .background((vm.testSucceeded ? Color.green : Color.red).opacity(0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke((vm.testSucceeded ? Color.green : Color.red).opacity(0.3), lineWidth: 1)
                    )
                    .cornerRadius(6)
                }
            }
            .padding(10)
        }
    }

    private var behaviorSection: some View {
        GroupBox(label: Label("实时执行与交互选项", systemImage: "slider.horizontal.3")) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("规划思考强度（HTTP / Responses 模式）")
                        .font(.system(size: 12.5, weight: .medium))
                    Picker("", selection: $config.planningEffort) {
                        ForEach(PlanningEffort.allCases) { effort in
                            Text(effort.label).tag(effort)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    Text("复杂多步/画设计稿任务请选「标准规划」或「深度规划」；简单单步点按可选「极速（无思考）」。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Toggle("缩短动作预览动画", isOn: $config.fastMode)
                Toggle("启用 macOS 控件树精准坐标（AXUIElement）", isOn: $config.useAccessibilityTree)
                Toggle("开启全屏透明标注层（高亮目标框与操作提示）", isOn: $config.showOverlayAnnotations)
                Toggle("语音播报（文字任务完成后朗读回复）", isOn: $config.speakResponses)

                HStack {
                    Text("播报语言")
                    Spacer()
                    Picker("", selection: $config.speechLocale) {
                        Text("中文 (zh-CN)").tag("zh-CN")
                        Text("English (en-US)").tag("en-US")
                    }
                    .frame(width: 160)
                }

                HStack {
                    Text("单次任务最大步数：\(config.maxSteps)")
                    Spacer()
                    Stepper("", value: $config.maxSteps, in: 5...80, step: 5)
                        .labelsHidden()
                }

                HStack {
                    Text(String(format: "步间等待时间：%.2f 秒", config.stepDelaySeconds))
                    Spacer()
                    Slider(value: $config.stepDelaySeconds, in: 0.15...2.0, step: 0.05)
                        .frame(width: 200)
                }

                HStack {
                    Text("截图最大边长：\(config.imageMaxDimension)px")
                    Spacer()
                    Picker("", selection: $config.imageMaxDimension) {
                        Text("1024px (最快)").tag(1024)
                        Text("1440px (推荐)").tag(1440)
                        Text("1920px (高清)").tag(1920)
                    }
                    .frame(width: 160)
                }
            }
            .padding(10)
        }
    }

    private var permissionsSection: some View {
        GroupBox(label: HStack {
            Label("macOS 系统权限状态", systemImage: "lock.shield")
            Spacer()
            Button("刷新状态") {
                permissions.refreshAll()
            }
            .font(.system(size: 11))
        }) {
            VStack(spacing: 10) {
                permissionRow(
                    title: "屏幕录制（Screen Recording）",
                    subtitle: "用于实时观察屏幕画面",
                    granted: permissions.hasScreenRecordingPermission,
                    actionTitle: "去授权",
                    action: {
                        permissions.requestScreenRecordingPermission()
                        permissions.openSystemSettings(pane: "Privacy_ScreenCapture")
                    }
                )
                Divider()
                permissionRow(
                    title: "辅助功能（Accessibility）",
                    subtitle: "用于模拟鼠标点击、拖拽、打字与快捷键",
                    granted: permissions.hasAccessibilityPermission,
                    actionTitle: "去授权",
                    action: {
                        permissions.requestAccessibilityPermission()
                        permissions.openSystemSettings(pane: "Privacy_Accessibility")
                    }
                )
                Divider()
                permissionRow(
                    title: "麦克风与语音识别",
                    subtitle: "用于自然语言语音下达指令",
                    granted: permissions.hasMicrophonePermission && permissions.hasSpeechPermission,
                    actionTitle: "请求权限",
                    action: {
                        permissions.requestMicrophoneAndSpeechPermissions()
                    }
                )

                if permissions.allCorePermissionsGranted {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(.green)
                        Text("核心权限（屏幕录制 + 辅助功能）已就绪，可以开始使用 AutoSky。")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.green)
                        Spacer()
                    }
                    .padding(8)
                    .background(Color.green.opacity(0.1))
                    .cornerRadius(8)
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundColor(.orange)
                        Text("请为 dist/AutoSky.app 开启未授权的权限。若授权后状态未更新，请重启 AutoSky。")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("重启 AutoSky") {
                            permissions.relaunchApp()
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.1))
                    .cornerRadius(8)
                }
            }
            .padding(10)
        }
    }

    private var shortcutsSection: some View {
        GroupBox(label: Label("全局快捷键", systemImage: "command")) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("唤起 / 隐藏悬浮胶囊")
                    Spacer()
                    Text("⌘ ⇧ K")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08))
                        .cornerRadius(6)
                }
                HStack {
                    Text("紧急停止当前任务（随时接管）")
                    Spacer()
                    Text("双击 Esc 或 ⌘⇧Esc")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.15))
                        .foregroundColor(.red)
                        .cornerRadius(6)
                }
            }
            .padding(10)
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer()
            if granted {
                Text("已授权")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.green)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
    }

    private func refreshCodexStatus() {
        vm.codexStatus = .checking
        let state = vm
        Task { @MainActor in
            state.codexStatus = await CodexPlanStreamClient.checkLoginStatus()
        }
    }

    private func runConnectionTest() {
        vm.isTesting = true
        vm.testResult = nil
        let state = vm

        if config.engineMode == .chatgptPlan {
            let model = config.codexModel
            let effort = config.codexEffort
            Task { @MainActor in
                defer { state.isTesting = false }
                do {
                    let reply = try await CodexPlanStreamClient.shared.testConnection(model: model, effort: effort)
                    state.testSucceeded = true
                    state.testResult = reply
                } catch {
                    state.testSucceeded = false
                    state.testResult = error.localizedDescription
                }
            }
            return
        }

        if config.engineMode == .httpResponses {
            let baseURL = config.httpBaseURL
            let apiKey = config.apiKey
            let model = config.httpModel
            let apiProtocol = config.httpAPIProtocol
            Task { @MainActor in
                defer { state.isTesting = false }
                do {
                    let reply = try await ResponsesStreamClient.shared.testConnection(
                        baseURL: baseURL,
                        apiKey: apiKey,
                        model: model,
                        apiProtocol: apiProtocol
                    )
                    state.testSucceeded = true
                    state.testResult = "已连通：\(reply)"
                } catch {
                    state.testSucceeded = false
                    state.testResult = error.localizedDescription
                }
            }
            return
        }

        let client = OmniRealtimeStreamClient()
        let test = Task { @MainActor in
            defer { client.disconnect(); state.isTesting = false }
            do {
                try client.connect(wsBaseURL: config.realtimeWSURL, apiKey: config.apiKey, model: config.realtimeModel)
                for _ in 0..<100 {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    if state.testResult != nil { return }
                }
                state.testSucceeded = false
                state.testResult = "连接超时"
            } catch {
                state.testSucceeded = false
                state.testResult = error.localizedDescription
            }
        }
        client.onSessionReady = {
            Task { @MainActor in
                state.testSucceeded = true
                state.testResult = "Realtime 已连接（未采集屏幕和语音）"
            }
        }
        client.onError = { message in
            Task { @MainActor in
                state.testSucceeded = false
                state.testResult = message
            }
        }
        _ = test
    }
}
