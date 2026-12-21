import AppKit
import SwiftUI

@MainActor
final class OverlayWindowController {
    static let shared = OverlayWindowController()

    private var window: NSWindow?
    private(set) var currentQuartzOrigin: CGPoint = .zero

    private init() {}

    func ensureWindow(forGlobalPoint point: CGPoint? = nil) {
        let targetScreen: NSScreen? = {
            if let point {
                let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                let nsPoint = NSPoint(x: point.x, y: primaryHeight - point.y)
                if let match = NSScreen.screens.first(where: { $0.frame.contains(nsPoint) }) {
                    return match
                }
            }
            let mouse = NSEvent.mouseLocation
            if let match = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
                return match
            }
            return NSScreen.screens.first ?? NSScreen.main
        }()
        guard let screen = targetScreen else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        currentQuartzOrigin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)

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

                // Multi-annotation freehand doodle loops + curved marker arrows + handwritten notes
                ForEach(state.annotations) { note in
                    DoodleAnnotationItemView(
                        note: note,
                        screenSize: geo.size,
                        anchor: labelAnchor(for: note, in: geo.size)
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.30, dampingFraction: 0.80), value: state.annotations)
        }
        .allowsHitTesting(false)
    }

    private func labelAnchor(for annotation: OverlayAnnotation, in size: CGSize) -> CGPoint? {
        let base: CGPoint
        if let rect = annotation.rect {
            let preferBelow = rect.minY < 96
            let y = preferBelow ? min(size.height - 46, rect.maxY + 28) : max(54, rect.minY - 28)
            base = CGPoint(x: rect.midX, y: y)
        } else if let pt = annotation.point {
            let preferBelow = pt.y < 104
            let y = preferBelow ? min(size.height - 46, pt.y + 38) : max(54, pt.y - 38)
            base = CGPoint(x: pt.x, y: y)
        } else {
            return nil
        }
        return CGPoint(
            x: max(120, min(size.width - 120, base.x)),
            y: max(54, min(size.height - 42, base.y))
        )
    }
}

// MARK: - Freehand Doodle / Sketch Overlay Components

private enum DoodlePalette {
    static let inks: [Color] = [
        Color(red: 1.00, green: 0.32, blue: 0.36), // Marker Coral Red
        Color(red: 0.08, green: 0.72, blue: 1.00), // Sketch Cyan
        Color(red: 1.00, green: 0.62, blue: 0.14), // Highlighter Amber
        Color(red: 0.56, green: 0.38, blue: 1.00)  // Violet Ink
    ]

    static func ink(for stepNumber: Int?) -> Color {
        let idx = max(0, (stepNumber ?? 1) - 1)
        return inks[idx % inks.count]
    }
}

/// Organic double-stroked freehand loop around a target (like circling with a marker pen).
private struct DoodleLoopShape: Shape {
    let seed: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.50
        let ry = rect.height * 0.48
        let steps = 42
        // Over-shoot slightly (1.16 full turns) so it looks authentically hand-circled.
        let totalAngle = Double.pi * 2.0 * 1.16
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = t * totalAngle - 0.35 + seed
            let wobble = 1.0
                + 0.055 * sin(a * 3.0 + seed * 2.1)
                + 0.032 * cos(a * 5.0 - seed * 1.7)
            let drift = (t > 0.85) ? (t - 0.85) * 0.18 : 0.0
            let px = cx + CGFloat(cos(a) * (wobble + drift)) * rx
            let py = cy + CGFloat(sin(a) * (wobble - drift * 0.5)) * ry
            if i == 0 {
                path.move(to: CGPoint(x: px, y: py))
            } else {
                path.addLine(to: CGPoint(x: px, y: py))
            }
        }
        return path
    }
}

/// Hand-drawn curved marker arrow from `from` to `to` with two imperfect arrowhead flicks.
private struct DoodleArrowShape: Shape {
    let from: CGPoint
    let to: CGPoint
    let bend: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let dx = to.x - from.x
        let dy = to.y - from.y
        let len = max(1, hypot(dx, dy))
        let nx = -dy / len
        let ny = dx / len
        let ctrl = CGPoint(x: (from.x + to.x) * 0.5 + nx * bend, y: (from.y + to.y) * 0.5 + ny * bend)

        // Slight trim so shaft stops cleanly at the loop edge
        path.move(to: from)
        path.addQuadCurve(to: to, control: ctrl)

        // Tangent at end of quadratic curve (ctrl -> to)
        let tx = to.x - ctrl.x
        let ty = to.y - ctrl.y
        let angle = atan2(ty, tx)
        let headLen: CGFloat = 11
        let left = CGPoint(
            x: to.x - cos(angle - 0.52) * headLen,
            y: to.y - sin(angle - 0.52) * headLen
        )
        let right = CGPoint(
            x: to.x - cos(angle + 0.52) * headLen,
            y: to.y - sin(angle + 0.52) * headLen
        )
        path.move(to: left)
        path.addLine(to: to)
        path.addLine(to: right)
        return path
    }
}

/// Hand-drawn slightly wobbly rounded frame for sketched notes / cards.
private struct DoodleNoteFrameShape: Shape {
    let seed: Double

    func path(in rect: CGRect) -> Path {
        let inset = rect.insetBy(dx: 2, dy: 2)
        var path = Path()
        let r: CGFloat = min(16, inset.height * 0.35)
        path.addRoundedRect(in: inset, cornerSize: CGSize(width: r, height: r), style: .continuous)
        return path
    }
}

@MainActor
private final class DoodleDrawAnim: ObservableObject {
    @Published var progress: CGFloat = 0
}

private struct DoodleAnnotationItemView: View {
    let note: OverlayAnnotation
    let screenSize: CGSize
    let anchor: CGPoint?
    @StateObject private var anim = DoodleDrawAnim()

    var body: some View {
        let ink = DoodlePalette.ink(for: note.stepNumber)
        let seed = Double((note.stepNumber ?? 1) * 13) * 0.41
        let tilt = Angle.degrees(((note.stepNumber ?? 1) % 2 == 0) ? 2.2 : -2.2)

        ZStack(alignment: .topLeading) {
            // Freehand sketched marker loop around the target (never a stiff box)
            if let rect = note.rect {
                DoodleLoopShape(seed: seed)
                    .trim(from: 0, to: anim.progress)
                    .stroke(
                        ink,
                        style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: ink.opacity(0.45), radius: 5)
                    .frame(width: max(56, rect.width + 24), height: max(40, rect.height + 18))
                    .position(x: rect.midX, y: rect.midY)
            } else if let pt = note.point {
                DoodleLoopShape(seed: seed)
                    .trim(from: 0, to: anim.progress)
                    .stroke(
                        ink,
                        style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: ink.opacity(0.45), radius: 5)
                    .frame(width: 96, height: 52)
                    .position(x: pt.x, y: pt.y)
            }

            if let pt = note.point, let anchor = anchor {
                let targetEdge = CGPoint(
                    x: pt.x + (anchor.x > pt.x ? 22 : (anchor.x < pt.x ? -22 : 0)),
                    y: pt.y + (anchor.y > pt.y ? 20 : -20)
                )
                let noteOrigin = CGPoint(
                    x: anchor.x,
                    y: anchor.y + (anchor.y > pt.y ? -14 : 14)
                )
                DoodleArrowShape(from: noteOrigin, to: targetEdge, bend: (seed.truncatingRemainder(dividingBy: 2) > 1 ? 18 : -18))
                    .trim(from: 0, to: anim.progress)
                    .stroke(
                        ink,
                        style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
                    )
                    .shadow(color: ink.opacity(0.40), radius: 4)

                // Handwritten doodle sticky note
                HStack(spacing: 6) {
                    if let num = note.stepNumber {
                        Text("\(num)")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .frame(width: 19, height: 19)
                            .background(ink)
                            .clipShape(Circle())
                    }
                    Text(note.label)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundColor(.primary.opacity(0.92))
                        .lineLimit(2)
                }
                .padding(.leading, note.stepNumber != nil ? 6 : 12)
                .padding(.trailing, 13)
                .padding(.vertical, 7)
                .background(
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        Capsule().fill(Color(red: 1.0, green: 0.99, blue: 0.94).opacity(0.76))
                    }
                )
                .overlay(
                    DoodleNoteFrameShape(seed: seed)
                        .stroke(ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                )
                .rotationEffect(tilt)
                .scaleEffect(0.88 + 0.12 * anim.progress)
                .opacity(Double(min(1, anim.progress * 1.4)))
                .position(x: anchor.x, y: anchor.y)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.44)) {
                anim.progress = 1.0
            }
        }
    }
}
