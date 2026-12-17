import SwiftUI

@MainActor
final class FloatingHUDViewModel: ObservableObject {
    @Published var inputText: String = ""
    @Published var isExpanded: Bool = false
    @Published var showLogs: Bool = false

    var targetSize: CGSize {
        if !isExpanded {
            return CGSize(width: 116, height: 116)
        }
        return CGSize(width: 544, height: showLogs ? 364 : 124)
    }
}

/// Skydive-inspired breathing luminous crystal orb.
struct SkydiveOrbView: View {
    let status: AgentStatus
    let isListening: Bool
    let size: CGFloat

    private var primaryColor: Color {
        if isListening { return Color(red: 1.0, green: 0.32, blue: 0.36) }
        switch status {
        case .idle: return Color(red: 0.22, green: 0.72, blue: 1.0)
        case .capturing, .thinking, .acting: return Color(red: 0.16, green: 0.85, blue: 0.98)
        case .paused: return Color(red: 1.0, green: 0.62, blue: 0.20)
        case .waitingUser: return Color(red: 0.98, green: 0.80, blue: 0.22)
        case .error: return Color(red: 1.0, green: 0.30, blue: 0.34)
        }
    }

    private var secondaryColor: Color {
        if isListening { return Color(red: 1.0, green: 0.52, blue: 0.28) }
        switch status {
        case .idle: return Color(red: 0.38, green: 0.42, blue: 1.0)
        case .capturing, .thinking, .acting: return Color(red: 0.42, green: 0.35, blue: 1.0)
        case .paused: return Color(red: 0.95, green: 0.40, blue: 0.18)
        case .waitingUser: return Color(red: 1.0, green: 0.56, blue: 0.18)
        case .error: return Color(red: 0.82, green: 0.16, blue: 0.38)
        }
    }

    private var isActiveMotion: Bool {
        isListening || status.isActive
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let breatheScale = 1.0 + 0.08 * sin(t * (isActiveMotion ? 4.2 : 2.0))
            let spinDegrees = (t * 140.0).truncatingRemainder(dividingBy: 360.0)

            ZStack {
                // Outer breathing aura (fades completely to transparent well inside panel bounds)
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [primaryColor.opacity(isActiveMotion ? 0.40 : 0.22), primaryColor.opacity(0.05), .clear],
                            center: .center,
                            startRadius: size * 0.25,
                            endRadius: size * 0.72
                        )
                    )
                    .frame(width: size * 1.48, height: size * 1.48)
                    .scaleEffect(breatheScale)

                // Rotating luminous energy ring when active
                if isActiveMotion {
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: [primaryColor, secondaryColor, .white.opacity(0.85), primaryColor],
                                center: .center
                            ),
                            lineWidth: max(2.0, size * 0.065)
                        )
                        .frame(width: size * 1.06, height: size * 1.06)
                        .rotationEffect(.degrees(spinDegrees))
                        .opacity(0.92)
                }

                // Core translucent 3D orb body
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [primaryColor, secondaryColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size, height: size)
                    .overlay(
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [.white.opacity(0.55), .clear],
                                    center: UnitPoint(x: 0.34, y: 0.28),
                                    startRadius: 1,
                                    endRadius: size * 0.55
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.75), .white.opacity(0.12)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.2
                            )
                    )
                    .shadow(color: primaryColor.opacity(0.38), radius: size * 0.18, x: 0, y: 3)

                // Minimal center glyph
                Image(systemName: centerIcon)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            }
        }
    }

    private var centerIcon: String {
        if isListening { return "waveform" }
        switch status {
        case .idle: return "sparkles"
        case .capturing, .thinking, .acting: return "sparkles"
        case .paused: return "pause.fill"
        case .waitingUser: return "questionmark"
        case .error: return "exclamationmark"
        }
    }
}

struct FloatingHUDView: View {
    @ObservedObject var vm: FloatingHUDViewModel
    @ObservedObject var engine: SkydiveAgentEngine
    @ObservedObject var speech: SpeechService
    @ObservedObject var config: AppConfig
    @ObservedObject var liveStream = LiveScreenStreamService.shared

    let onOpenSettings: () -> Void
    let onResize: (CGSize) -> Void

    @FocusState private var isInputFocused: Bool

    var body: some View {
        Group {
            if !vm.isExpanded {
                collapsedOrbView
            } else {
                expandedCapsuleView
            }
        }
        .onChange(of: vm.isExpanded) { _, expanded in
            onResize(vm.targetSize)
            if expanded {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    isInputFocused = true
                }
            }
        }
        .onChange(of: vm.showLogs) { _, _ in
            onResize(vm.targetSize)
        }
        .onChange(of: engine.status) { _, newStatus in
            // Auto-expand when waiting for user confirmation or on error so user sees it immediately
            if case .waitingUser = newStatus, !vm.isExpanded {
                vm.isExpanded = true
            } else if case .error = newStatus, !vm.isExpanded {
                vm.isExpanded = true
            }
        }
    }

    // MARK: - Collapsed Skydive Floating Orb

    private var collapsedOrbView: some View {
        ZStack {
            SkydiveOrbView(
                status: engine.status,
                isListening: speech.isListening || engine.isLiveVoiceStreaming,
                size: 52
            )
            .contentShape(Circle())
            .onTapGesture {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    vm.isExpanded = true
                }
            }
            .help("点击展开 AutoSky (⌘⇧K) · 拖拽移动位置")
        }
        .frame(width: 116, height: 116)
        .background(Color.clear)
    }

    // MARK: - Expanded Sleek Capsule

    private var expandedCapsuleView: some View {
        VStack(spacing: 0) {
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    // Mini Skydive Orb — click to collapse back into floating orb
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                            vm.showLogs = false
                            vm.isExpanded = false
                        }
                    } label: {
                        SkydiveOrbView(
                            status: engine.status,
                            isListening: speech.isListening || engine.isLiveVoiceStreaming,
                            size: 26
                        )
                        .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .help("收起为悬浮球 (⌘⇧K)")

                    // Clean natural language input
                    TextField(placeholderText, text: $vm.inputText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.primary)
                        .focused($isInputFocused)
                        .onSubmit {
                            sendInput()
                        }

                    // Voice mic
                    Button(action: handleVoiceTap) {
                        let micActive = speech.isListening || engine.isLiveVoiceStreaming
                        Image(systemName: micActive ? "waveform.circle.fill" : "mic.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(micActive ? .red : .secondary)
                            .frame(width: 30, height: 30)
                            .background(micActive ? Color.red.opacity(0.16) : Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(engine.isLiveVoiceStreaming ? "关闭实时语音" : "语音指令")

                    // Action controls
                    if engine.status.isActive || engine.status == .paused {
                        Button(action: { engine.togglePause() }) {
                            Image(systemName: engine.status == .paused ? "play.fill" : "pause.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.orange)
                                .frame(width: 28, height: 28)
                                .background(Color.orange.opacity(0.16))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(engine.status == .paused ? "继续" : "暂停")

                        Button(action: { engine.emergencyStop() }) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(Color.red)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("停止 (⌘⇧Esc)")
                    } else {
                        Button(action: sendInput) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 28, height: 28)
                                .background(
                                    vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? Color.gray.opacity(0.38)
                                    : Color.cyan
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("发送 (Enter)")
                    }
                }

                // Minimal bottom status bar
                HStack(spacing: 6) {
                    Text(statusSubtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor({
                            if case .error = engine.status { return .red }
                            return .secondary
                        }())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .onTapGesture {
                            if !vm.showLogs { vm.showLogs = true }
                        }

                    Spacer()

                    if liveStream.isStreaming {
                        HStack(spacing: 4) {
                            Circle().fill(Color.red).frame(width: 5.5, height: 5.5)
                            Text("LIVE")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(.red)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.12))
                        .clipShape(Capsule())
                    }

                    Button(action: onOpenSettings) {
                        Text(activeModelLabel)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 120)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("点击切换模型或设置")

                    Button(action: { vm.showLogs.toggle() }) {
                        HStack(spacing: 3) {
                            Image(systemName: vm.showLogs ? "chevron.up" : "list.bullet")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(engine.logs.isEmpty ? "日志" : "\(engine.stepCount) 步")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .frame(width: 21, height: 21)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("设置")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // Expandable Plan-Act Checklist + Step Logs
            if vm.showLogs {
                Divider().opacity(0.3)

                if !engine.planChecklist.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(engine.planChecklist.enumerated()), id: \.offset) { _, item in
                            let isDone = item.hasPrefix("[x]") || item.hasPrefix("[X]") || item.hasPrefix("☑") || item.hasPrefix("✅")
                            HStack(spacing: 6) {
                                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 10))
                                    .foregroundColor(isDone ? .green : .secondary)
                                Text(item.replacingOccurrences(of: "[x] ", with: "").replacingOccurrences(of: "[X] ", with: "").replacingOccurrences(of: "[ ] ", with: ""))
                                    .font(.system(size: 11, weight: isDone ? .regular : .medium))
                                    .foregroundColor(isDone ? .secondary : .primary)
                                    .strikethrough(isDone)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.04))

                    Divider().opacity(0.25)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if engine.logs.isEmpty {
                                Text("暂无记录。输入或说出你想让 AutoSky 完成的任务。")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            } else {
                                ForEach(engine.logs) { log in
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(logColor(for: log.kind))
                                            .frame(width: 6, height: 6)
                                            .padding(.top, 5)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(log.title)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundColor(.primary)
                                            Text(log.detail)
                                                .font(.system(size: 11))
                                                .foregroundColor(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .textSelection(.enabled)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .id(log.id)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .frame(height: 216)
                    .onChange(of: engine.logs.count) { _, _ in
                        if let lastId = engine.logs.last?.id {
                            withAnimation {
                                proxy.scrollTo(lastId, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    engine.status.isActive ? Color.cyan.opacity(0.55) : Color.white.opacity(0.24),
                    lineWidth: 1.1
                )
        )
        .shadow(color: .black.opacity(0.20), radius: 12, x: 0, y: 5)
        .padding(18)
        .background(Color.clear)
        .onChange(of: speech.transcript) { _, newValue in
            if speech.isListening && !newValue.isEmpty {
                vm.inputText = newValue
            }
        }
    }

    // MARK: - Helpers

    private var activeModelLabel: String {
        switch config.engineMode {
        case .httpResponses:
            let m = config.httpModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return m.isEmpty ? "API 模型" : m
        case .chatgptPlan:
            let m = config.codexModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return m.isEmpty ? "ChatGPT 订阅" : m
        case .omniRealtime:
            let m = config.realtimeModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return m.isEmpty ? "Realtime" : m
        }
    }

    private var placeholderText: String {
        if engine.isLiveVoiceStreaming {
            return engine.isUserSpeaking ? "正在听你说话…" : "实时语音已开启，直接说话…"
        }
        if speech.isListening {
            return "正在听你说话…"
        }
        if engine.status.isActive {
            return "执行中，随时输入补充指令…"
        }
        if case .waitingUser(let msg) = engine.status {
            return "回复确认：\(msg)"
        }
        return "告诉 AutoSky 要做什么… (⌘⇧K)"
    }

    private var statusSubtitle: String {
        if let err = speech.errorMessage { return "语音提示：\(err)" }
        if !engine.progress.isEmpty { return engine.progress }
        switch engine.status {
        case .paused: return engine.lastAssistantMessage
        case .capturing where engine.isLiveVoiceStreaming: return engine.isUserSpeaking ? "正在听" : "语音已连接"
        case .idle: return engine.lastAssistantMessage.isEmpty ? "就绪 · 点左侧圆球收起" : engine.lastAssistantMessage
        case .waitingUser(let msg): return "需要确认：\(msg)"
        case .error(let err): return "错误：\(err)"
        default: return engine.status.label
        }
    }

    private func sendInput() {
        let trimmed = vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if speech.isListening {
            speech.stopListening(submitFinal: false)
        }
        vm.inputText = ""
        engine.submitInstruction(trimmed)
    }

    private func handleVoiceTap() {
        if config.engineMode == .httpResponses || config.engineMode == .chatgptPlan {
            speech.toggleListening { finalText in
                vm.inputText = ""
                engine.submitInstruction(finalText)
            }
            return
        }
        engine.toggleLiveVoiceSession()
    }

    private func logColor(for kind: AgentStepLog.Kind) -> Color {
        switch kind {
        case .user: return .blue
        case .thinking: return .purple
        case .action: return .cyan
        case .done: return .green
        case .error: return .red
        case .system: return .orange
        }
    }
}
