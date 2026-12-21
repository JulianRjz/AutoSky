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
                    // Ultra-refined Skydive-style breathing aurora hairline around the active display
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.cyan.opacity(anim.glowPhase ? 0.62 : 0.24),
                                    Color(red: 0.42, green: 0.56, blue: 1.0).opacity(anim.glowPhase ? 0.48 : 0.18),
                                    Color.mint.opacity(anim.glowPhase ? 0.52 : 0.20)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: anim.glowPhase ? 2.6 : 1.6
                        )
                        .ignoresSafeArea()
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                                anim.glowPhase = true
                            }
                        }
                }

                // Active visual annotation (liquid glass highlight box + concentric click ripple + callout pill)
                if let annotation = state.activeAnnotation {
                    if let rect = annotation.rect {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.cyan.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.75), Color.cyan.opacity(0.85)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1.6
                                    )
                            )
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }

                    if let start = annotation.point, let end = annotation.endPoint, annotation.actionType == .drag {
                        Path { path in
                            path.move(to: start)
                            path.addLine(to: end)
                        }
                        .stroke(
                            LinearGradient(
                                colors: [Color.cyan.opacity(0.35), Color.cyan.opacity(0.9)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            style: StrokeStyle(lineWidth: 2.0, lineCap: .round, dash: [5, 5])
                        )
                    }

                    if let pt = annotation.point {
                        ZStack {
                            // Outer soft liquid water ripple
                            Circle()
                                .stroke(Color.cyan.opacity(0.55), lineWidth: 1.8)
                                .frame(width: 56, height: 56)
                                .scaleEffect(anim.pulseScale * 1.12)
                                .opacity(max(0, Double(1.85 - anim.pulseScale * 1.1)))

                            // Inner crisp ripple ring
                            Circle()
                                .stroke(Color.white.opacity(0.82), lineWidth: 1.4)
                                .frame(width: 34, height: 34)
                                .scaleEffect(anim.pulseScale)
                                .opacity(max(0, Double(1.75 - anim.pulseScale)))

                            // Luminous tap droplet
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [.white, Color.cyan],
                                        center: .topLeading,
                                        startRadius: 1,
                                        endRadius: 8
                                    )
                                )
                                .frame(width: 10, height: 10)
                                .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.2))
                        }
                        .position(x: pt.x, y: pt.y)
                        .id(state.pulseCounter)
                        .onAppear {
                            anim.pulseScale = 0.45
                            withAnimation(.easeOut(duration: 0.72).repeatForever(autoreverses: false)) {
                                anim.pulseScale = 1.65
                            }
                        }
                    }

                    // Liquid Glass floating callout pill near target
                    if let anchor = labelAnchor(for: annotation, in: geo.size) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color.cyan)
                                .frame(width: 5.5, height: 5.5)
                            Text(annotation.label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.primary.opacity(0.92))
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5.5)
                        .background(
                            ZStack {
                                Capsule().fill(.ultraThinMaterial)
                                Capsule().fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.45), Color.white.opacity(0.16)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            }
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.82), Color.cyan.opacity(0.42)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.9
                                )
                        )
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
