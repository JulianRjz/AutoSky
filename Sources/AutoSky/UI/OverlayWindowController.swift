import AppKit
import SwiftUI

@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    private var window: NSWindow?

    private init() {}

    func ensureWindow() {
        guard let screen = NSScreen.main else { return }

        if let existing = window {
            existing.setFrame(screen.frame, display: true)
            existing.orderFrontRegardless()
            return
        }

        let overlayWindow = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        overlayWindow.isOpaque = false
        overlayWindow.backgroundColor = .clear
        overlayWindow.hasShadow = false
        overlayWindow.ignoresMouseEvents = true
        overlayWindow.level = .screenSaver
        overlayWindow.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        overlayWindow.contentView = NSHostingView(rootView: ScreenOverlayView(state: OverlayState.shared))
        overlayWindow.orderFrontRegardless()

        self.window = overlayWindow
    }
}

@MainActor
final class OverlayAnimState: ObservableObject {
    @Published var glowPhase: Bool = false
    @Published var pulseScale: CGFloat = 0.6
}

struct ScreenOverlayView: View {
    @ObservedObject var state: OverlayState
    @ObservedObject var liveStream = LiveScreenStreamService.shared
    @StateObject private var anim = OverlayAnimState()

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if state.isSessionActive {
                    // Subtle glowing ambient frame around the display
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.cyan.opacity(anim.glowPhase ? 0.78 : 0.35),
                                    Color.blue.opacity(anim.glowPhase ? 0.65 : 0.28),
                                    Color.indigo.opacity(anim.glowPhase ? 0.75 : 0.32)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: anim.glowPhase ? 4.5 : 2.5
                        )
                        .shadow(color: Color.cyan.opacity(0.45), radius: 14)
                        .ignoresSafeArea()
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
                                anim.glowPhase = true
                            }
                        }

                    // Top floating status pill
                    if !state.statusBanner.isEmpty {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(liveStream.isStreaming ? Color.red : Color.cyan)
                                .frame(width: 8, height: 8)
                                .shadow(color: liveStream.isStreaming ? .red : .cyan, radius: 5)
                            Text(liveStream.isStreaming ? String(format: "LIVE %.1ffps", liveStream.actualFPS) : "AutoSky")
                                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                .foregroundColor(liveStream.isStreaming ? .red : .cyan)
                            Text(state.statusBanner)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text("双击 Esc / 动鼠标 接管")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white.opacity(0.68))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.12))
                                .clipShape(Capsule())
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.76))
                                .overlay(
                                    Capsule()
                                        .stroke(Color.cyan.opacity(0.45), lineWidth: 1)
                                )
                        )
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 38)
                    }
                }

                // Active visual annotation (highlight box + target reticle + drag line + label)
                if let annotation = state.activeAnnotation {
                    if let rect = annotation.rect {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.cyan.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.cyan, lineWidth: 2.5)
                            )
                            .shadow(color: Color.cyan.opacity(0.55), radius: 10)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }

                    if let start = annotation.point, let end = annotation.endPoint, annotation.actionType == .drag {
                        Path { path in
                            path.move(to: start)
                            path.addLine(to: end)
                        }
                        .stroke(
                            Color.cyan,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5])
                        )
                    }

                    if let pt = annotation.point {
                        ZStack {
                            Circle()
                                .stroke(Color.cyan.opacity(0.8), lineWidth: 2.5)
                                .frame(width: 44, height: 44)
                                .scaleEffect(anim.pulseScale)
                                .opacity(Double(1.8 - anim.pulseScale))

                            Circle()
                                .fill(Color.cyan)
                                .frame(width: 11, height: 11)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: 2)
                                )
                                .shadow(color: .cyan, radius: 8)
                        }
                        .position(x: pt.x, y: pt.y)
                        .id(state.pulseCounter)
                        .onAppear {
                            anim.pulseScale = 0.5
                            withAnimation(.easeOut(duration: 0.75).repeatForever(autoreverses: false)) {
                                anim.pulseScale = 1.65
                            }
                        }
                    }

                    // Callout badge near target
                    if let anchor = labelAnchor(for: annotation, in: geo.size) {
                        Text(annotation.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(Color.black.opacity(0.84))
                                    .overlay(
                                        Capsule().stroke(Color.cyan.opacity(0.8), lineWidth: 1.2)
                                    )
                            )
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                            .position(x: anchor.x, y: anchor.y)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }

    private func labelAnchor(for annotation: OverlayAnnotation, in size: CGSize) -> CGPoint? {
        let base: CGPoint
        if let rect = annotation.rect {
            base = CGPoint(x: rect.midX, y: max(56, rect.minY - 22))
        } else if let pt = annotation.point {
            base = CGPoint(x: pt.x, y: max(56, pt.y - 32))
        } else {
            return nil
        }
        return CGPoint(
            x: max(110, min(size.width - 110, base.x)),
            y: max(56, min(size.height - 40, base.y))
        )
    }
}
