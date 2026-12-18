import SwiftUI
import AVFoundation

enum SettingsTab: String, CaseIterable, Identifiable {
    case model = "模型"
    case general = "通用"
    case permissions = "权限"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .model: return "cpu"
        case .general: return "slider.horizontal.3"
        case .permissions: return "lock.shield"
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var selectedTab: SettingsTab = .model
    @Published var showAPIKey: Bool = false
    @Published var showAdvanced: Bool = false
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
        VStack(spacing: 0) {
            // Compact Header + Tab Switcher
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 28, height: 28)
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                    }
                    Text("AutoSky")
                        .font(.system(size: 15, weight: .bold))
                }

                Spacer()

                Picker("", selection: $vm.selectedTab) {
                    ForEach(SettingsTab.allCases) { tab in
                        Label(tab.rawValue, systemImage: tab.icon).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch vm.selectedTab {
                    case .model:
                        modelTab
                    case .general:
                        generalTab
                    case .permissions:
                        permissionsTab
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 500, height: 470)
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

    // MARK: - Tab 1: Model

    private var modelTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Mode Segmented Picker
            VStack(alignment: .leading, spacing: 6) {
                Text("连接方式")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Picker("", selection: $config.engineMode) {
                    ForEach(TransportEngineMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .onChange(of: config.engineMode) { _, _ in
                    vm.testResult = nil
                }
            }

            // Mode-specific fields in one clean card
            VStack(alignment: .leading, spacing: 10) {
                if config.engineMode == .dualVision {
                    fieldRow("接口地址") {
                        TextField("网关 /v1", text: $config.httpBaseURL).textFieldStyle(.roundedBorder)
                    }
                    fieldRow("视觉模型") {
                        TextField("gt-6.1-te-a", text: $config.httpModel).textFieldStyle(.roundedBorder)
                    }
                    apiKeyRow
                    fieldRow("规划强度") {
                        Picker("", selection: $config.planningEffort) {
                            Text("不规划").tag(PlanningEffort.none)
                            Text("快慢双模").tag(PlanningEffort.adaptive)
                            Text("标准").tag(PlanningEffort.low)
                            Text("深度").tag(PlanningEffort.medium)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    Text("Pi 管理持续会话，桌面操作统一由 Responses SSE（Set-of-Mark + 红十字准星 + DSH CUA）执行。")
                        .font(.caption).foregroundColor(.secondary)
                } else if config.engineMode == .httpResponses {
                    fieldRow("接口地址") {
                        TextField("https://api.openai.com/v1", text: $config.httpBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    fieldRow("模型名称") {
                        TextField("gpt-4.1", text: $config.httpModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    apiKeyRow
                    Divider().padding(.vertical, 2)
                    fieldRow("接口协议") {
                        Picker("", selection: $config.httpAPIProtocol) {
                            Text("自动").tag(HTTPAPIProtocol.auto)
                            Text("Responses").tag(HTTPAPIProtocol.responses)
                            Text("Chat").tag(HTTPAPIProtocol.chatCompletions)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    fieldRow("规划强度") {
                        Picker("", selection: $config.planningEffort) {
                            Text("不规划").tag(PlanningEffort.none)
                            Text("快慢双模").tag(PlanningEffort.adaptive)
                            Text("标准").tag(PlanningEffort.low)
                            Text("深度").tag(PlanningEffort.medium)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    if config.planningEffort == .adaptive {
                        Text("首轮规划与纠偏用慢思考，中间执行自动切极速无思考")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.leading, 80)
                    }
                } else if config.engineMode == .chatgptPlan {
                    HStack(spacing: 8) {
                        Image(systemName: vm.codexStatus.isUsable ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundColor(vm.codexStatus.isUsable ? .green : .orange)
                        Text(vm.codexStatus.summary)
                            .font(.system(size: 12))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("刷新") { refreshCodexStatus() }
                            .controlSize(.small)
                    }
                    Divider().padding(.vertical, 2)
                    fieldRow("指定模型") {
                        TextField("留空使用默认订阅模型", text: $config.codexModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    fieldRow("思考强度") {
                        Picker("", selection: $config.codexEffort) {
                            Text("极速").tag("none")
                            Text("标准").tag("low")
                            Text("深度").tag("medium")
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                } else {
                    fieldRow("WS 地址") {
                        TextField("wss://dashscope.aliyuncs.com/api-ws/v1/realtime", text: $config.realtimeWSURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    fieldRow("模型名称") {
                        TextField("qwen-omni-turbo-realtime", text: $config.realtimeModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    fieldRow("视觉网关") {
                        TextField("留空自动从 WS 地址推导 /v1", text: $config.httpBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    apiKeyRow
                    fieldRow("规划强度") {
                        Picker("", selection: $config.planningEffort) {
                            Text("不规划").tag(PlanningEffort.none)
                            Text("快慢双模").tag(PlanningEffort.adaptive)
                            Text("标准").tag(PlanningEffort.low)
                            Text("深度").tag(PlanningEffort.medium)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                    Text("Realtime 仅负责实时语音文字互转与拟人语音播报，思考、对话与桌面操作统一由 Pi + Responses SSE 执行。")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Connection Test Bar
            HStack(spacing: 10) {
                Button(action: runConnectionTest) {
                    HStack(spacing: 6) {
                        if vm.isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "bolt.horizontal.fill")
                                .font(.system(size: 11))
                        }
                        Text(vm.isTesting ? "测试中..." : "测试连接")
                    }
                    .frame(minWidth: 88)
                }
                .disabled(vm.isTesting)

                if let result = vm.testResult {
                    Text(result)
                        .font(.system(size: 11.5))
                        .foregroundColor(vm.testSucceeded ? .green : .red)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .help("复制结果")
                } else {
                    Spacer()
                }
            }
        }
    }

    // MARK: - Tab 2: General

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("移动鼠标自动暂停交权", isOn: $config.mouseOverrideEnabled)
                Divider()
                Toggle("屏幕高亮标注（显示目标框与提示）", isOn: $config.showOverlayAnnotations)
                Divider()
                Toggle("辅助功能树精准定位（Set-of-Mark）", isOn: $config.useAccessibilityTree)
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Voice & Human-like TTS card
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("语音回复（随时对话 ⌥Space 自动播报）", isOn: $config.speakResponses)
                    Spacer()
                    Button("试听") {
                        SpeechService.shared.speak("你好，我是 AutoSky，随时可以和我对话操控电脑。")
                    }
                    .controlSize(.small)
                }

                Divider()

                fieldRow("音色来源") {
                    Picker("", selection: $config.ttsProvider) {
                        ForEach(TTSProviderMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                if config.ttsProvider == .cloudAPI {
                    fieldRow("拟人音色") {
                        Picker("", selection: $config.ttsVoice) {
                            Text("Nova · 温暖女声").tag("nova")
                            Text("Coral · 自然女声").tag("coral")
                            Text("Shimmer · 清亮女声").tag("shimmer")
                            Text("Alloy · 柔和中性").tag("alloy")
                            Text("Echo · 沉稳男声").tag("echo")
                            Text("Onyx · 磁性男声").tag("onyx")
                        }
                        .labelsHidden()
                    }
                    fieldRow("TTS 模型") {
                        TextField("tts-1 或 gpt-4o-mini-tts", text: $config.ttsModel)
                            .textFieldStyle(.roundedBorder)
                    }
                    Text("默认复用模型接口与 Key，若当前接口不支持 /audio/speech 将自动切换系统自然音色")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else {
                    let voices = SpeechService.availableSystemVoices(for: config.speechLocale)
                    fieldRow("系统音色") {
                        Picker("", selection: $config.ttsSystemVoiceID) {
                            Text("自动选择最佳音色").tag("")
                            ForEach(voices, id: \.identifier) { v in
                                let qTag = v.quality == .premium ? " [高品质]" : (v.quality == .enhanced ? " [增强]" : "")
                                Text("\(v.name)\(qTag)").tag(v.identifier)
                            }
                        }
                        .labelsHidden()
                    }
                    Text("可在 macOS 系统设置 → 辅助功能 → 朗读内容 中下载 Siri / 增强中文音色")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            DisclosureGroup("高级参数", isExpanded: $vm.showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(config.engineMode == .dualVision ? "快速模式（持续观察并验证后续动作）" : "缩短动作预览动画", isOn: $config.fastMode)
                    if config.engineMode == .dualVision && config.fastMode {
                        Text("模型规划可见控件的连续操作，本地逐步验证并执行；界面变化时重新规划。")
                            .font(.caption).foregroundColor(.secondary)
                    }

                    if config.engineMode == .dualVision {
                        Text("本地追踪采集上限 30 FPS")
                    } else {
                        HStack {
                            Text(String(format: "采集帧率：%.1f FPS", config.streamFPS))
                            Spacer()
                            Slider(value: $config.streamFPS, in: 0.5...4.0, step: 0.5).frame(width: 170)
                        }
                    }

                    HStack {
                        Text(String(format: "步间延迟：%.2f 秒", config.stepDelaySeconds))
                        Spacer()
                        Slider(value: $config.stepDelaySeconds, in: 0.1...2.0, step: 0.05).frame(width: 170)
                    }

                    HStack {
                        Text("截图尺寸")
                        Spacer()
                        Picker("", selection: $config.imageMaxDimension) {
                            Text("1024px").tag(1024)
                            Text("1280px").tag(1280)
                            Text("1440px").tag(1440)
                            Text("1920px").tag(1920)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }

                    HStack {
                        Text("播报语言")
                        Spacer()
                        Picker("", selection: $config.speechLocale) {
                            Text("中文").tag("zh-CN")
                            Text("English").tag("en-US")
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }

                    fieldRow("TTS 地址") {
                        TextField("留空则复用主接口地址", text: $config.ttsBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }

                    fieldRow("TTS Key") {
                        SecureField("留空则复用主 API Key", text: $config.ttsAPIKey)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.top, 8)
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - Tab 3: Permissions & Shortcuts

    private var permissionsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 10) {
                permissionRow(
                    title: "屏幕录制",
                    subtitle: "实时观察桌面画面",
                    granted: permissions.hasScreenRecordingPermission
                ) {
                    permissions.requestScreenRecordingPermission()
                    permissions.openSystemSettings(pane: "Privacy_ScreenCapture")
                }
                Divider()
                permissionRow(
                    title: "辅助功能",
                    subtitle: "精准定位控件与键鼠操控",
                    granted: permissions.hasAccessibilityPermission
                ) {
                    permissions.requestAccessibilityPermission()
                    permissions.openSystemSettings(pane: "Privacy_Accessibility")
                }
                Divider()
                permissionRow(
                    title: "麦克风与语音",
                    subtitle: "语音下达桌面指令（可选）",
                    granted: permissions.hasMicrophonePermission && permissions.hasSpeechPermission
                ) {
                    permissions.requestMicrophoneAndSpeechPermissions()
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                if permissions.allCorePermissionsGranted {
                    Label("核心权限已就绪", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.green)
                } else {
                    Label("请先开启屏幕录制与辅助功能", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.orange)
                }
                Spacer()
                Button("刷新") { permissions.refreshAll() }.controlSize(.small)
                Button("重启生效") { permissions.relaunchApp() }.controlSize(.small)
            }

            // Compact Shortcuts
            VStack(spacing: 8) {
                shortcutRow("呼出 / 隐藏悬浮窗", keys: "⌘ ⇧ K")
                Divider()
                shortcutRow("紧急停止任务", keys: "⌘ ⇧ Esc")
            }
            .padding(12)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: - Shared Rows

    private var apiKeyRow: some View {
        fieldRow("API Key") {
            HStack(spacing: 6) {
                Group {
                    if vm.showAPIKey {
                        TextField("sk-...", text: $config.apiKey)
                    } else {
                        SecureField("sk-...", text: $config.apiKey)
                    }
                }
                .textFieldStyle(.roundedBorder)

                Button { vm.showAPIKey.toggle() } label: {
                    Image(systemName: vm.showAPIKey ? "eye.slash" : "eye")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func fieldRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
                .frame(width: 68, alignment: .leading)
            content()
        }
    }

    private func permissionRow(title: String, subtitle: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundColor(.secondary)
            }
            Spacer()
            if granted {
                Text("已授权")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.green)
            } else {
                Button("去授权", action: action).controlSize(.small)
            }
        }
    }

    private func shortcutRow(_ title: String, keys: String) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5))
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08))
                .cornerRadius(5)
        }
    }

    // MARK: - Actions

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

        if config.engineMode == .dualVision {
            Task { @MainActor in
                defer { state.isTesting = false }
                do {
                    let client = try DeepSeekVision(base: config.httpBaseURL, key: config.apiKey)
                    defer { client.close() }
                    try await client.test()
                    state.testSucceeded = true
                    state.testResult = "已连通 · DeepSeek 视觉测试通过"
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
                    state.testResult = "已连通 · \(reply)"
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
                state.testResult = "Realtime WebSocket 已连通"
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
