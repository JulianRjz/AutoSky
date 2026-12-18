import SwiftUI

@MainActor
final class FloatingHUDViewModel: ObservableObject {
    @Published var inputText: String = ""
    @Published var isExpanded: Bool = false
    @Published var showLogs: Bool = false

    func targetSize(isLiveActive: Bool) -> CGSize {
        if isExpanded {
            return CGSize(width: 520, height: showLogs ? 336 : 96)
        }
        if isLiveActive {
            return CGSize(width: 472, height: 52)
        }
        return CGSize(width: 64, height: 64)
    }
}

/// Skydive / Siri-inspired fluid liquid-plasma 3D orb (zero outer shadow/box).
struct SkydiveOrbView: View {
    let status: AgentStatus
    let isListening: Bool
    let size: CGFloat

    private var palette: (base: Color, c1: Color, c2: Color, c3: Color, core: Color) {
        if isListening {
            return (
                Color(red: 0.18, green: 0.05, blue: 0.12),
                Color(red: 1.00, green: 0.28, blue: 0.42),
                Color(red: 1.00, green: 0.56, blue: 0.26),
                Color(red: 0.92, green: 0.24, blue: 0.78),
                Color(red: 1.00, green: 0.88, blue: 0.86)
            )
        }
        switch status {
        case .idle:
            return (
                Color(red: 0.05, green: 0.10, blue: 0.22),
                Color(red: 0.18, green: 0.78, blue: 1.00),
                Color(red: 0.44, green: 0.42, blue: 1.00),
                Color(red: 0.14, green: 0.92, blue: 0.84),
                Color(red: 0.88, green: 0.97, blue: 1.00)
            )
        case .capturing, .thinking, .acting:
            return (
                Color(red: 0.04, green: 0.12, blue: 0.24),
                Color(red: 0.08, green: 0.90, blue: 1.00),
                Color(red: 0.48, green: 0.34, blue: 1.00),
                Color(red: 0.22, green: 1.00, blue: 0.76),
                Color(red: 0.94, green: 1.00, blue: 1.00)
            )
        case .paused:
            return (
                Color(red: 0.18, green: 0.10, blue: 0.04),
                Color(red: 1.00, green: 0.64, blue: 0.18),
                Color(red: 0.98, green: 0.42, blue: 0.22),
                Color(red: 1.00, green: 0.82, blue: 0.36),
                Color(red: 1.00, green: 0.95, blue: 0.84)
            )
        case .waitingUser:
            return (
                Color(red: 0.18, green: 0.13, blue: 0.03),
                Color(red: 1.00, green: 0.82, blue: 0.20),
                Color(red: 1.00, green: 0.54, blue: 0.18),
                Color(red: 0.98, green: 0.92, blue: 0.48),
                Color(red: 1.00, green: 0.98, blue: 0.88)
            )
        case .error:
            return (
                Color(red: 0.20, green: 0.04, blue: 0.08),
                Color(red: 1.00, green: 0.24, blue: 0.32),
                Color(red: 0.88, green: 0.16, blue: 0.44),
                Color(red: 1.00, green: 0.48, blue: 0.36),
                Color(red: 1.00, green: 0.86, blue: 0.88)
            )
        }
    }

    private var speed: Double {
        if isListening { return 2.8 }
        if status.isActive { return 2.4 }
        return 0.95
    }

    private var overlayGlyph: String? {
        switch status {
        case .paused: return "pause.fill"
        case .waitingUser: return "questionmark"
        case .error: return "exclamationmark"
        default: return nil
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate * speed
            let pal = palette
            let r = size
            // Gentle liquid droplet squish & float
            let scaleX = 1.0 + 0.028 * sin(t * 1.4)
            let scaleY = 1.0 - 0.028 * sin(t * 1.4)
            let floatY = (size > 36 ? 1.6 : 0.0) * sin(t * 1.1)

            ZStack {
                // Deep translucent glass sphere with swirling internal plasma blobs
                ZStack {
                    // Deep base
                    Circle().fill(pal.base)

                    // Fluid plasma blob 1 (orbiting)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [pal.c1.opacity(0.95), pal.c1.opacity(0.0)],
                                center: .center,
                                startRadius: 0,
                                endRadius: r * 0.56
                            )
                        )
                        .frame(width: r * 1.12, height: r * 1.12)
                        .offset(
                            x: r * 0.24 * cos(t * 1.15),
                            y: r * 0.24 * sin(t * 0.92)
                        )
                        .blendMode(.plusLighter)

                    // Fluid plasma blob 2 (counter-orbiting)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [pal.c2.opacity(0.92), pal.c2.opacity(0.0)],
                                center: .center,
                                startRadius: 0,
                                endRadius: r * 0.54
                            )
                        )
                        .frame(width: r * 1.08, height: r * 1.08)
                        .offset(
                            x: r * 0.26 * cos(-t * 0.85 + 2.1),
                            y: r * 0.22 * sin(t * 1.32 + 1.2)
                        )
                        .blendMode(.plusLighter)

                    // Fluid plasma blob 3 (harmonic shimmer)
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [pal.c3.opacity(0.85), pal.c3.opacity(0.0)],
                                center: .center,
                                startRadius: 0,
                                endRadius: r * 0.48
                            )
                        )
                        .frame(width: r * 0.96, height: r * 0.96)
                        .offset(
                            x: r * 0.20 * sin(t * 1.65 + 0.7),
                            y: r * 0.25 * cos(t * 1.05 + 3.4)
                        )
                        .blendMode(.plusLighter)

                    // Luminous breathing heart core
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [pal.core.opacity(0.85), pal.core.opacity(0.0)],
                                center: .center,
                                startRadius: 0,
                                endRadius: r * 0.34
                            )
                        )
                        .frame(width: r * 0.68, height: r * 0.68)
                        .scaleEffect(0.88 + 0.18 * sin(t * 2.1))
                        .offset(
                            x: r * 0.08 * cos(t * 1.8),
                            y: r * 0.08 * sin(t * 1.5)
                        )
                        .blendMode(.plusLighter)

                    // Subtle swirling caustic ribbon
                    Circle()
                        .stroke(
                            AngularGradient(
                                colors: [.clear, pal.core.opacity(0.55), pal.c1.opacity(0.4), .clear, pal.c3.opacity(0.45), .clear],
                                center: .center
                            ),
                            lineWidth: max(1.5, r * 0.08)
                        )
                        .frame(width: r * 0.76, height: r * 0.76)
                        .blur(radius: r * 0.06)
                        .rotationEffect(.degrees((t * 75).truncatingRemainder(dividingBy: 360)))
                        .blendMode(.plusLighter)

                    // Crisp liquid-glass top specular crescent
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.65), .white.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: r * 0.58, height: r * 0.28)
                        .offset(y: -r * 0.26)
                        .blur(radius: r * 0.025)

                    // Bottom internal caustic reflection
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [.clear, pal.c1.opacity(0.55)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: r * 0.56, height: r * 0.20)
                        .offset(y: r * 0.32)
                        .blur(radius: r * 0.04)
                }
                .frame(width: r, height: r)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.75), .white.opacity(0.18), pal.c1.opacity(0.45)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.0
                        )
                )
                .scaleEffect(x: scaleX, y: scaleY)
                .offset(y: floatY)

                if let glyph = overlayGlyph {
                    Image(systemName: glyph)
                        .font(.system(size: r * 0.34, weight: .bold))
                        .foregroundStyle(.white.opacity(0.95))
                }
            }
        }
    }
}

struct FloatingHUDView: View {
    @ObservedObject var vm: FloatingHUDViewModel
    @ObservedObject var engine: SkydiveAgentEngine
    @ObservedObject var speech: SpeechService
    @ObservedObject var config: AppConfig
    @ObservedObject var liveStream = LiveScreenStreamService.shared
    @ObservedObject var overlayState = OverlayState.shared

    let onOpenSettings: () -> Void
    let onResize: (CGSize) -> Void

    @FocusState private var isInputFocused: Bool

    private var isLiveBarActive: Bool {
        engine.status.isActive
            || engine.status == .paused
            || speech.isListening
            || speech.isContinuousMode
            || speech.isSpeaking
            || engine.isLiveVoiceStreaming
    }

    private func syncPanelSize() {
        onResize(vm.targetSize(isLiveActive: isLiveBarActive))
    }

    var body: some View {
        Group {
            if vm.isExpanded {
                expandedCapsuleView
            } else if isLiveBarActive {
                liveActionBarView
            } else {
                collapsedOrbView
            }
        }
        .onChange(of: vm.isExpanded) { _, expanded in
            syncPanelSize()
            if expanded {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    isInputFocused = true
                }
            }
        }
        .onChange(of: vm.showLogs) { _, _ in
            syncPanelSize()
        }
        .onChange(of: speech.isListening) { _, _ in
            syncPanelSize()
        }
        .onChange(of: speech.isContinuousMode) { _, _ in
            syncPanelSize()
        }
        .onChange(of: speech.isSpeaking) { _, _ in
            syncPanelSize()
        }
        .onChange(of: engine.isLiveVoiceStreaming) { _, _ in
            syncPanelSize()
        }
        .onChange(of: engine.status) { _, newStatus in
            // Auto-expand when waiting for user confirmation or on error so user sees it immediately
            if case .waitingUser = newStatus, !vm.isExpanded {
                vm.isExpanded = true
            } else if case .error = newStatus, !vm.isExpanded {
                vm.isExpanded = true
            }
            syncPanelSize()
        }
    }

    // MARK: - Unified Live Action Bar (Orb + Top Docked Action Bar)

    private var liveActionBarView: some View {
        HStack(spacing: 10) {
            // Live 3D orb fused on the left — click to expand full command capsule
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                    vm.isExpanded = true
                }
            } label: {
                SkydiveOrbView(
                    status: engine.status,
                    isListening: speech.isListening || engine.isLiveVoiceStreaming,
                    size: 32
                )
                .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .help("展开指令输入框与执行日志 (⌘⇧K)")

            // Live status + current action text (tap to expand)
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    if speech.isSpeaking {
                        Text("🔊 播报中")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.mint)
                    } else if speech.isListening || speech.isContinuousMode {
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(Color.pink)
                                .frame(width: 5.5, height: 5.5)
                            Text("随时对话中")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.pink.opacity(0.95))
                        }
                    } else if liveStream.isStreaming {
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 5.5, height: 5.5)
                            Text(String(format: "LIVE %.1f", liveStream.actualFPS))
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.red.opacity(0.95))
                        }
                    } else {
                        Text(engine.status == .paused ? "已暂停" : "AutoSky")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(engine.status == .paused ? .orange : .cyan)
                    }

                    if engine.stepCount > 0 {
                        Text("第 \(engine.stepCount) 步")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white.opacity(0.65))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }

                    Spacer(minLength: 0)
                }

                Text(liveBarHeadline)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.95))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                    vm.isExpanded = true
                    vm.showLogs = true
                }
            }

            // Quick interactive controls right on the bar
            HStack(spacing: 6) {
                Button(action: handleVoiceTap) {
                    let voiceOn = speech.isListening || speech.isContinuousMode || engine.isLiveVoiceStreaming
                    Image(systemName: voiceOn ? "waveform.circle.fill" : "mic.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(voiceOn ? .white : .white.opacity(0.85))
                        .frame(width: 26, height: 26)
                        .background(voiceOn ? Color.pink : Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("开启 / 关闭随时语音对话 (⌥Space)")

                if engine.status.isActive || engine.status == .paused {
                    Button(action: { engine.togglePause() }) {
                        Image(systemName: engine.status == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.orange)
                            .frame(width: 26, height: 26)
                            .background(Color.orange.opacity(0.18))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(engine.status == .paused ? "继续执行" : "暂停执行")

                    Button(action: { engine.emergencyStop() }) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 26, height: 26)
                            .background(Color.red.opacity(0.9))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("停止任务 (⌘⇧Esc)")
                }

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                        vm.isExpanded = true
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("展开输入与步骤清单")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(width: 464, height: 46)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.76))
                .background(.ultraThinMaterial, in: Capsule())
        )
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: engine.status == .paused
                            ? [Color.orange.opacity(0.7), Color.white.opacity(0.18)]
                            : [Color.cyan.opacity(0.65), Color.indigo.opacity(0.45), Color.white.opacity(0.22)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1.0
                )
        )
        .padding(3)
        .background(Color.clear)
    }

    private var liveBarHeadline: String {
        if speech.isListening && !speech.transcript.isEmpty { return "「\(speech.transcript)」" }
        if speech.isSpeaking && !engine.lastAssistantMessage.isEmpty { return engine.lastAssistantMessage }
        if !engine.progress.isEmpty { return engine.progress }
        if !overlayState.statusBanner.isEmpty { return overlayState.statusBanner }
        if !engine.currentGoal.isEmpty { return engine.currentGoal }
        if speech.isContinuousMode { return "请直接说话，说完停顿 1 秒自动执行 (⌥Space 关闭)" }
        return statusSubtitle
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
        .frame(width: 64, height: 64)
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
                        let micActive = speech.isListening || speech.isContinuousMode || engine.isLiveVoiceStreaming
                        Image(systemName: micActive ? "waveform.circle.fill" : "mic.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(micActive ? .pink : .secondary)
                            .frame(width: 30, height: 30)
                            .background(micActive ? Color.pink.opacity(0.16) : Color.primary.opacity(0.06))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(engine.isLiveVoiceStreaming || speech.isContinuousMode ? "关闭随时语音对话 (⌥Space)" : "开启随时语音对话 (⌥Space)")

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
        .padding(4)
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
        case .dualVision: return "Pi · SSE 双模"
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
        if !vm.showLogs {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                vm.isExpanded = false
            }
        }
    }

    private func handleVoiceTap() {
        if config.engineMode != .omniRealtime {
            SpeechService.shared.toggleContinuousConversation { finalText in
                vm.inputText = ""
                engine.submitInstruction(finalText)
            }
            if SpeechService.shared.isContinuousMode && !vm.showLogs {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    vm.isExpanded = false
                }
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
