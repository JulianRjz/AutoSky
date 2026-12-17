import SwiftUI

@MainActor
final class FloatingHUDViewModel: ObservableObject {
    @Published var inputText: String = ""
    @Published var showLogs: Bool = false
}

struct FloatingHUDView: View {
    @ObservedObject var engine: SkydiveAgentEngine
    @ObservedObject var speech: SpeechService
    @ObservedObject var config: AppConfig
    @ObservedObject var liveStream = LiveScreenStreamService.shared
    @StateObject private var vm = FloatingHUDViewModel()

    let onOpenSettings: () -> Void
    let onResizeHeight: (CGFloat) -> Void

    private var statusColor: Color {
        switch engine.status {
        case .idle: return .green
        case .capturing, .thinking, .acting: return .cyan
        case .paused: return .orange
        case .waitingUser: return .yellow
        case .error: return .red
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Main Skydive-style floating capsule
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    // Status orb
                    ZStack {
                        Circle()
                            .fill(statusColor.opacity(0.25))
                            .frame(width: 24, height: 24)
                        Circle()
                            .fill(statusColor)
                            .frame(width: 10, height: 10)
                            .shadow(color: statusColor.opacity(0.8), radius: 5)
                    }

                    // Natural language input
                    TextField(placeholderText, text: $vm.inputText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.primary)
                        .onSubmit {
                            sendInput()
                        }

                    // Realtime microphone
                    Button(action: handleVoiceTap) {
                        let micActive = speech.isListening || engine.isLiveVoiceStreaming
                        Image(systemName: micActive ? "waveform.circle.fill" : "mic.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(micActive ? .red : .secondary)
                            .frame(width: 30, height: 30)
                            .background(micActive ? Color.red.opacity(0.16) : Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(engine.isLiveVoiceStreaming ? "关闭全双工实时语音流" : "开启实时语音")

                    // Primary send / pause / stop controls
                    if engine.status.isActive || engine.status == .paused {
                        Button(action: { engine.togglePause() }) {
                            Image(systemName: engine.status == .paused ? "play.fill" : "pause.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.orange)
                                .frame(width: 30, height: 30)
                                .background(Color.orange.opacity(0.16))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(engine.status == .paused ? "继续执行" : "暂停")

                        Button(action: { engine.emergencyStop() }) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.red)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("立即停止 (⌘⇧Esc)")
                    } else {
                        Button(action: sendInput) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 30, height: 30)
                                .background(vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : Color.cyan)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("发送指令 (Enter)")
                    }
                }

                // Bottom status strip
                HStack(spacing: 8) {
                    Text(statusSubtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor({
                            if case .error = engine.status { return .red }
                            return .secondary
                        }())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .onTapGesture {
                            if !vm.showLogs {
                                toggleLogs()
                            }
                        }
                        .help("点击展开完整步骤与报错日志")

                    Spacer()

                    if liveStream.isStreaming {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                            Text("LIVE")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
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
                            .frame(maxWidth: 130)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("点击切换模型或修改设置")

                    Button(action: toggleLogs) {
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
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("打开设置")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            // Expandable real-time step log panel
            if vm.showLogs {
                Divider()
                    .opacity(0.35)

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

                    Divider()
                        .opacity(0.25)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if engine.logs.isEmpty {
                                Text("暂无执行记录。输入或说出你想让 AutoSky 完成的桌面任务。")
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
                    .frame(height: 220)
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
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    engine.status.isActive ? Color.cyan.opacity(0.6) : Color.white.opacity(0.22),
                    lineWidth: 1.2
                )
        )
        .padding(8)
        .onChange(of: speech.transcript) { _, newValue in
            if speech.isListening && !newValue.isEmpty {
                vm.inputText = newValue
            }
        }
    }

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
        if let err = speech.errorMessage {
            return "语音提示：\(err)"
        }
        if !engine.progress.isEmpty { return engine.progress }
        switch engine.status {
        case .paused: return engine.lastAssistantMessage
        case .capturing where engine.isLiveVoiceStreaming: return engine.isUserSpeaking ? "正在听" : "语音已连接"
        case .idle:
            return engine.lastAssistantMessage.isEmpty ? "就绪" : engine.lastAssistantMessage
        case .waitingUser(let msg):
            return "需要确认：\(msg)"
        case .error(let err):
            return "错误：\(err)"
        default:
            return engine.status.label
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

    private func toggleLogs() {
        vm.showLogs.toggle()
        onResizeHeight(vm.showLogs ? 336 : 112)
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
