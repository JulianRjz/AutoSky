import SwiftUI

@MainActor
final class FloatingHUDViewModel: ObservableObject {
    @Published var inputText: String = ""
    @Published var isExpanded: Bool = false
    @Published var showLogs: Bool = false
    @Published var isHoveringMiniBar: Bool = false
    @Published var showEffortPicker: Bool = false

    func targetSize(isLiveActive: Bool) -> CGSize {
        if isExpanded {
            return CGSize(width: 540, height: showLogs ? 358 : 104)
        }
        // Always keep Skydive's compact Orb + small Liquid Glass bar below (never a wide horizontal bar).
        return CGSize(width: isLiveActive ? 210 : 148, height: 98)
    }
}

/// Skydive / Siri-inspired fluid liquid-plasma 3D orb (zero outer shadow/box).
struct SkydiveOrbView: View {
    let status: AgentStatus
    let isListening: Bool
    let size: CGFloat
    var audioLevel: CGFloat = 0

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
            // Gentle liquid droplet squish, audio-reactive bloom & float
            let audioPulse = 1.0 + Double(audioLevel) * 0.14
            let scaleX = (1.0 + 0.028 * sin(t * 1.4)) * audioPulse
            let scaleY = (1.0 - 0.028 * sin(t * 1.4)) * audioPulse
            let floatY = (size > 36 ? 1.6 : 0.0) * sin(t * 1.1)

            ZStack {
                // Razor-thin rotating aurora status ring while active or listening
                if status.isActive || isListening {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [
                                    pal.c1.opacity(0.05),
                                    pal.c1.opacity(0.88),
                                    pal.core.opacity(0.95),
                                    pal.c2.opacity(0.75),
                                    pal.c3.opacity(0.10)
                                ],
                                center: .center
                            ),
                            lineWidth: size > 40 ? 2.0 : 1.5
                        )
                        .frame(width: r + (size > 40 ? 7 : 5), height: r + (size > 40 ? 7 : 5))
                        .rotationEffect(.degrees((t * 110).truncatingRemainder(dividingBy: 360)))
                        .scaleEffect(1.0 + Double(audioLevel) * 0.10)
                }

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
            } else {
                orbWithLiquidBarView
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
        let voiceOn = speech.isListening || speech.isContinuousMode || engine.isLiveVoiceStreaming
        return HStack(spacing: 11) {
            // Live 3D orb fused on the left — click to expand command capsule
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                    vm.isExpanded = true
                }
            } label: {
                SkydiveOrbView(
                    status: engine.status,
                    isListening: voiceOn,
                    size: 32
                )
                .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .help("展开指令输入框与执行日志 (⌘⇧K)")

            // Live status + current action headline
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if speech.isSpeaking {
                        HStack(spacing: 4) {
                            Circle().fill(Color.mint).frame(width: 5, height: 5)
                            Text("播报中")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.mint.opacity(0.95))
                        }
                    } else if voiceOn {
                        HStack(spacing: 4) {
                            Circle().fill(Color(red: 1.0, green: 0.35, blue: 0.52)).frame(width: 5, height: 5)
                            Text(engine.isUserSpeaking ? "正在听你说话" : "实时语音对话")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(Color(red: 1.0, green: 0.55, blue: 0.68))
                        }
                    } else if liveStream.isStreaming {
                        HStack(spacing: 4) {
                            Circle().fill(Color.cyan).frame(width: 5, height: 5)
                            Text(engine.status == .paused ? "已暂停" : "执行中")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(engine.status == .paused ? .orange : .cyan.opacity(0.95))
                        }
                    } else {
                        Text(engine.status == .paused ? "已暂停" : "AutoSky")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(engine.status == .paused ? .orange : .primary.opacity(0.65))
                    }

                    if engine.stepCount > 0 {
                        Text("\(engine.stepCount) 步")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.primary.opacity(0.62))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.32))
                            .clipShape(Capsule())
                    }

                    Spacer(minLength: 0)
                }

                Text(liveBarHeadline)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.primary.opacity(0.92))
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

            // Sleek circular controls
            HStack(spacing: 6) {
                Button(action: handleVoiceTap) {
                    Image(systemName: voiceOn ? "waveform" : "mic.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(voiceOn ? .white : .primary.opacity(0.78))
                        .frame(width: 27, height: 27)
                        .background(
                            voiceOn
                                ? LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.28, blue: 0.46), Color(red: 0.96, green: 0.42, blue: 0.32)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                : LinearGradient(
                                    colors: [Color.white.opacity(0.45), Color.white.opacity(0.22)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                        )
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("开启 / 关闭实时语音对话")

                if engine.status.isActive || engine.status == .paused {
                    Button(action: { engine.togglePause() }) {
                        Image(systemName: engine.status == .paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.orange)
                            .frame(width: 27, height: 27)
                            .background(Color.orange.opacity(0.18))
                            .overlay(Circle().strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.6))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(engine.status == .paused ? "继续执行" : "暂停执行")

                    Button(action: { engine.emergencyStop() }) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 27, height: 27)
                            .background(
                                LinearGradient(
                                    colors: [Color(red: 0.98, green: 0.28, blue: 0.30), Color(red: 0.86, green: 0.16, blue: 0.24)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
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
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.primary.opacity(0.68))
                        .frame(width: 25, height: 25)
                        .background(Color.white.opacity(0.35))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("展开输入与步骤时间线")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(width: 460, height: 48)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.36),
                            Color.white.opacity(0.10),
                            Color.white.opacity(0.20)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), Color.white.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                    .padding(1)
            }
        )
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(liquidGlassRim(voiceOn: voiceOn), lineWidth: 1.1)
        )
        .padding(3)
        .background(Color.clear)
    }

    private func liquidGlassRim(voiceOn: Bool) -> LinearGradient {
        if voiceOn {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.75),
                    Color(red: 1.0, green: 0.42, blue: 0.58).opacity(0.68),
                    Color(red: 1.0, green: 0.68, blue: 0.42).opacity(0.42)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if engine.status == .paused {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.72),
                    Color.orange.opacity(0.65),
                    Color.white.opacity(0.24)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if engine.status.isActive {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.80),
                    Color.cyan.opacity(0.68),
                    Color(red: 0.52, green: 0.48, blue: 1.0).opacity(0.48)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [
                Color.white.opacity(0.68),
                Color.white.opacity(0.18),
                Color.white.opacity(0.34)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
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

    // MARK: - Audio-Reactive 4-Bar Waveform

    private struct AudioWaveformBars: View {
        let level: CGFloat
        let activeColor: Color

        var body: some View {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate * 6.5
                let boosted = max(0.18, min(1.0, Double(level) * 1.35 + 0.16))
                HStack(spacing: 2) {
                    ForEach(0..<4, id: \.self) { idx in
                        let phase = Double(idx) * 1.15
                        let wave = 0.55 + 0.45 * abs(sin(t + phase))
                        let h = max(3.5, 13.0 * boosted * wave)
                        Capsule()
                            .fill(activeColor)
                            .frame(width: 2.3, height: h)
                    }
                }
                .frame(height: 14)
            }
        }
    }

    // MARK: - Skydive Floating Orb + Small Liquid Glass Bar Below (Default & Live Voice/Task)

    private var orbWithLiquidBarView: some View {
        let voiceOn = speech.isListening || speech.isContinuousMode || engine.isLiveVoiceStreaming
        let showQuickActions = vm.isHoveringMiniBar || voiceOn || engine.status.isActive || engine.status == .paused
        return VStack(spacing: 7) {
            SkydiveOrbView(
                status: engine.status,
                isListening: voiceOn,
                size: 52,
                audioLevel: voiceOn ? engine.liveAudioLevel : 0
            )
            .frame(width: 62, height: 62)
            .contentShape(Circle())
            .onTapGesture {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    vm.isExpanded = true
                }
            }
            .help("点击展开 AutoSky (⌘⇧K) · 拖拽移动位置")

            HStack(spacing: 6) {
                if voiceOn {
                    AudioWaveformBars(
                        level: engine.liveAudioLevel,
                        activeColor: Color(red: 1.0, green: 0.28, blue: 0.48)
                    )
                } else {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 5.5, height: 5.5)
                }

                Text(miniBarLabel(voiceOn: voiceOn))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.88))
                    .lineLimit(1)

                if showQuickActions {
                    Button(action: handleVoiceTap) {
                        Image(systemName: voiceOn ? "xmark" : "mic.fill")
                            .font(.system(size: voiceOn ? 8 : 9, weight: .bold))
                            .foregroundColor(voiceOn ? .white : .primary.opacity(0.75))
                            .frame(width: 18, height: 18)
                            .background(
                                voiceOn
                                    ? LinearGradient(
                                        colors: [Color(red: 1.0, green: 0.28, blue: 0.46), Color(red: 0.96, green: 0.42, blue: 0.32)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                    : LinearGradient(
                                        colors: [Color.white.opacity(0.55), Color.white.opacity(0.28)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                            )
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                    .help(voiceOn ? "结束实时语音" : "开启实时语音对话")

                    if vm.isHoveringMiniBar && !voiceOn {
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                                vm.isExpanded = true
                            }
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundColor(.primary.opacity(0.72))
                                .frame(width: 18, height: 18)
                                .background(Color.white.opacity(0.42))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                        .help("展开输入框")
                    }

                    if (engine.status.isActive || engine.status == .paused) && !voiceOn {
                        Button(action: { engine.emergencyStop() }) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 18, height: 18)
                                .background(Color.red.opacity(0.9))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                        .help("停止任务")
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, showQuickActions ? 5 : 10)
            .frame(height: 26)
            .background(
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.42),
                                Color.white.opacity(0.14),
                                Color.white.opacity(0.24)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.55), Color.white.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                        .padding(0.8)
                }
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(liquidGlassRim(voiceOn: voiceOn), lineWidth: 1.0)
            )
            .contentShape(Capsule())
            .onTapGesture {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    vm.isExpanded = true
                    if engine.status.isActive {
                        vm.showLogs = true
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .onHover { hovering in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                vm.isHoveringMiniBar = hovering
            }
        }
    }

    private func miniBarLabel(voiceOn: Bool) -> String {
        if speech.isSpeaking { return "播报中" }
        if voiceOn {
            return engine.isUserSpeaking ? "正在听…" : "实时语音"
        }
        if engine.status == .paused { return "已暂停" }
        if engine.status.isActive {
            return engine.stepCount > 0 ? "第 \(engine.stepCount) 步" : "执行中…"
        }
        return "AutoSky"
    }

    private var collapsedOrbView: some View {
        orbWithLiquidBarView
    }

    // MARK: - Expanded Skydive Obsidian Glass Capsule

    private var expandedCapsuleView: some View {
        let micActive = speech.isListening || speech.isContinuousMode || engine.isLiveVoiceStreaming
        return VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 11) {
                    // Mini Skydive Orb — click to collapse back into floating orb
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                            vm.showLogs = false
                            vm.isExpanded = false
                        }
                    } label: {
                        SkydiveOrbView(
                            status: engine.status,
                            isListening: micActive,
                            size: 28
                        )
                        .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .help("收起为悬浮球 (⌘⇧K)")

                    // Crisp natural language input
                    TextField(placeholderText, text: $vm.inputText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundColor(.primary)
                        .focused($isInputFocused)
                        .onSubmit {
                            sendInput()
                        }

                    // Voice conversation button
                    Button(action: handleVoiceTap) {
                        Image(systemName: micActive ? "waveform" : "mic.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(micActive ? .white : .primary.opacity(0.75))
                            .frame(width: 30, height: 30)
                            .background(
                                micActive
                                    ? LinearGradient(
                                        colors: [Color(red: 1.0, green: 0.28, blue: 0.46), Color(red: 0.96, green: 0.42, blue: 0.32)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                    : LinearGradient(
                                        colors: [Color.white.opacity(0.48), Color.white.opacity(0.22)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                            )
                            .overlay(Circle().strokeBorder(Color.white.opacity(micActive ? 0.45 : 0.65), lineWidth: 0.6))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(micActive ? "关闭实时语音对话" : "开启实时语音对话")

                    // Action controls
                    if engine.status.isActive || engine.status == .paused {
                        Button(action: { engine.togglePause() }) {
                            Image(systemName: engine.status == .paused ? "play.fill" : "pause.fill")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.orange)
                                .frame(width: 30, height: 30)
                                .background(Color.orange.opacity(0.18))
                                .overlay(Circle().strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.6))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(engine.status == .paused ? "继续" : "暂停")

                        Button(action: { engine.emergencyStop() }) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 30, height: 30)
                                .background(
                                    LinearGradient(
                                        colors: [Color(red: 0.98, green: 0.28, blue: 0.30), Color(red: 0.86, green: 0.16, blue: 0.24)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("停止 (⌘⇧Esc)")
                    } else {
                        let hasInput = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        Button(action: sendInput) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(hasInput ? .white : .primary.opacity(0.35))
                                .frame(width: 30, height: 30)
                                .background(
                                    hasInput
                                        ? LinearGradient(
                                            colors: [Color(red: 0.12, green: 0.72, blue: 1.0), Color(red: 0.32, green: 0.48, blue: 1.0)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                        : LinearGradient(
                                            colors: [Color.white.opacity(0.38), Color.white.opacity(0.18)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                )
                                .overlay(Circle().strokeBorder(Color.white.opacity(hasInput ? 0.50 : 0.60), lineWidth: 0.6))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!hasInput)
                        .help("发送 (Enter)")
                    }
                }

                // Minimal glass footer strip
                HStack(spacing: 7) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 5.5, height: 5.5)

                    Text(statusSubtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor({
                            if case .error = engine.status { return .red }
                            return .secondary
                        }())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .onTapGesture {
                            if !vm.showLogs {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    vm.showLogs = true
                                }
                            }
                        }

                    Spacer()

                    if liveStream.isStreaming {
                        HStack(spacing: 4) {
                            Circle().fill(Color.cyan).frame(width: 4.5, height: 4.5)
                            Text("运行中")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.cyan)
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(Color.cyan.opacity(0.14))
                        .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.5))
                        .clipShape(Capsule())
                    }

                    if engine.isLiveVoiceStreaming {
                        Text("实时语音")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundColor(Color(red: 1.0, green: 0.30, blue: 0.48))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.pink.opacity(0.14))
                            .overlay(Capsule().strokeBorder(Color.pink.opacity(0.35), lineWidth: 0.6))
                            .clipShape(Capsule())
                    } else if vm.showEffortPicker {
                        HStack(spacing: 3) {
                            ForEach([
                                (PlanningEffort.none, "极速", Color(red: 1.00, green: 0.46, blue: 0.24)),
                                (PlanningEffort.adaptive, "智能", Color(red: 0.08, green: 0.72, blue: 1.00)),
                                (PlanningEffort.low, "标准", Color(red: 0.14, green: 0.78, blue: 0.56)),
                                (PlanningEffort.medium, "深度", Color(red: 0.58, green: 0.42, blue: 1.00))
                            ], id: \.0) { effort, title, tint in
                                let selected = (config.planningEffort == effort)
                                Button {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                                        config.planningEffort = effort
                                        vm.showEffortPicker = false
                                    }
                                } label: {
                                    Text(title)
                                        .font(.system(size: 10, weight: selected ? .heavy : .semibold, design: .rounded))
                                        .foregroundColor(selected ? .white : .primary.opacity(0.75))
                                        .padding(.horizontal, 7.5)
                                        .padding(.vertical, 3)
                                        .background(
                                            selected
                                                ? Capsule().fill(tint)
                                                : Capsule().fill(Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2.5)
                        .background(
                            Capsule()
                                .fill(Color(red: 1.0, green: 0.99, blue: 0.94).opacity(0.72))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.cyan.opacity(0.55), lineWidth: 1.2)
                        )
                        .transition(.scale(scale: 0.88).combined(with: .opacity))
                    } else {
                        Button {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                                vm.showEffortPicker = true
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "scribble.variable")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundColor(.cyan)
                                Text(activeModelLabel)
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(.primary.opacity(0.82))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.42))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.75), lineWidth: 0.8))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .transition(.scale(scale: 0.92).combined(with: .opacity))
                        .help("切换思考强度")
                    }

                    Button(action: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.showLogs.toggle()
                        }
                    }) {
                        HStack(spacing: 3.5) {
                            Image(systemName: vm.showLogs ? "chevron.up" : "list.bullet")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(engine.logs.isEmpty ? "步骤" : "\(engine.stepCount) 步")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(.primary.opacity(vm.showLogs ? 0.90 : 0.72))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(vm.showLogs ? 0.52 : 0.34))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.65), lineWidth: 0.6))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(.primary.opacity(0.72))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.34))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.60), lineWidth: 0.6))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("设置")
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)

            // Expandable Plan-Act Checklist + Refined Glass Timeline Logs
            if vm.showLogs {
                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(height: 0.6)

                if !engine.planChecklist.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(engine.planChecklist.enumerated()), id: \.offset) { _, item in
                            let isDone = item.hasPrefix("[x]") || item.hasPrefix("[X]") || item.hasPrefix("☑") || item.hasPrefix("✅")
                            HStack(spacing: 7) {
                                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(isDone ? .green : .secondary)
                                Text(item.replacingOccurrences(of: "[x] ", with: "").replacingOccurrences(of: "[X] ", with: "").replacingOccurrences(of: "[ ] ", with: ""))
                                    .font(.system(size: 11.5, weight: isDone ? .regular : .medium))
                                    .foregroundColor(isDone ? .secondary : .primary)
                                    .strikethrough(isDone)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.18))

                    Rectangle()
                        .fill(Color.white.opacity(0.40))
                        .frame(height: 0.6)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if engine.logs.isEmpty {
                                Text("暂无记录。输入或说出你想让 AutoSky 完成的任务。")
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                    .padding(.vertical, 28)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            } else {
                                ForEach(engine.logs) { log in
                                    HStack(alignment: .top, spacing: 10) {
                                        Circle()
                                            .fill(logColor(for: log.kind))
                                            .frame(width: 6.5, height: 6.5)
                                            .padding(.top, 5)
                                        VStack(alignment: .leading, spacing: 2.5) {
                                            Text(log.title)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.primary)
                                            if !log.detail.isEmpty {
                                                Text((try? AttributedString(markdown: log.detail, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(log.detail))
                                                    .font(.system(size: 11))
                                                    .foregroundColor(.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                    .textSelection(.enabled)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(Color.white.opacity(0.26))
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(
                                                    LinearGradient(
                                                        colors: [Color.white.opacity(0.25), Color.clear],
                                                        startPoint: .top,
                                                        endPoint: .center
                                                    )
                                                )
                                        }
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(
                                                LinearGradient(
                                                    colors: [Color.white.opacity(0.70), Color.white.opacity(0.20)],
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                ),
                                                lineWidth: 0.65
                                            )
                                    )
                                    .padding(.horizontal, 11)
                                    .id(log.id)
                                }
                            }
                        }
                        .padding(.vertical, 10)
                    }
                    .frame(height: 230)
                    .onChange(of: engine.logs.count) { _, _ in
                        if let lastId = engine.logs.last?.id {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(lastId, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 26, style: .continuous).fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.32),
                            Color.white.opacity(0.08),
                            Color.white.opacity(0.18)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.40), Color.white.opacity(0.0)],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.34)
                        )
                    )
                    .padding(1)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(liquidGlassRim(voiceOn: micActive), lineWidth: 1.1)
        )
        .padding(4)
        .background(Color.clear)
        .onChange(of: speech.transcript) { _, newValue in
            if speech.isListening && !newValue.isEmpty {
                vm.inputText = newValue
            }
        }
    }

    private var statusDotColor: Color {
        if engine.isLiveVoiceStreaming || speech.isListening { return Color(red: 1.0, green: 0.35, blue: 0.52) }
        switch engine.status {
        case .idle: return .mint
        case .capturing, .thinking, .acting: return .cyan
        case .paused: return .orange
        case .waitingUser: return .yellow
        case .error: return .red
        }
    }

    // MARK: - Helpers

    private var activeModelLabel: String {
        if engine.isLiveVoiceStreaming {
            return "实时语音"
        }
        switch config.planningEffort {
        case .none: return "极速"
        case .adaptive: return "智能"
        case .low: return "标准"
        case .medium: return "深度"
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
        // Clicking the voice/chat button always toggles the full-duplex Realtime voice session.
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
