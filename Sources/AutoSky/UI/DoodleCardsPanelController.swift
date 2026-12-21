import AppKit
import SwiftUI

/// Manages one independent, freely draggable Liquid-Glass doodle sticky-note `NSPanel` per card.
/// New cards scatter organically across open desktop space (whiteboard mode) and remember where
/// you last dragged a card so future notes open nearby without piling on top of each other.
@MainActor
final class DoodleCardsPanelController: NSObject, NSWindowDelegate {
    static let shared = DoodleCardsPanelController()

    private var panels: [UUID: NSPanel] = [:]
    private let cardWidth: CGFloat = 392
    private let defaultOriginKey = "autosky.lastDoodleCardOrigin"
    private var scatterStep: Int = 0

    private override init() {
        super.init()
    }

    private func estimatedHeight(for card: DoodleCard) -> CGFloat {
        let lines = max(2, card.content.filter { $0 == "\n" }.count + (card.content.count / 30) + 1)
        return min(340, max(138, CGFloat(lines) * 24 + 86))
    }

    private func loadPreferredOrigin() -> CGPoint? {
        guard let str = UserDefaults.standard.string(forKey: defaultOriginKey) else { return nil }
        let pt = NSPointFromString(str)
        return (pt.x > 0 || pt.y > 0) ? pt : nil
    }

    private func savePreferredOrigin(_ origin: CGPoint) {
        UserDefaults.standard.set(NSStringFromPoint(origin), forKey: defaultOriginKey)
    }

    private func nextWhiteboardFrame(for card: DoodleCard, on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let h = estimatedHeight(for: card)
        let pad: CGFloat = 24

        // Natural whiteboard stagger offsets so multiple notes fan out playfully across open space.
        let offsets: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: -54, y: -42),
            CGPoint(x: 42, y: -76),
            CGPoint(x: -96, y: 28),
            CGPoint(x: 24, y: 58)
        ]
        let offset = offsets[scatterStep % offsets.count]
        scatterStep += 1

        let baseOrigin: CGPoint
        if let saved = loadPreferredOrigin(), visible.insetBy(dx: -40, dy: -40).contains(saved) {
            baseOrigin = saved
        } else {
            // Default balanced right-center whiteboard cluster (never jammed in the very corner)
            baseOrigin = CGPoint(
                x: visible.maxX - cardWidth - 52,
                y: visible.midY - h * 0.5 + 48
            )
        }

        let rawX = baseOrigin.x + offset.x
        let rawY = baseOrigin.y + offset.y
        let clampedX = max(visible.minX + pad, min(visible.maxX - cardWidth - pad, rawX))
        let clampedY = max(visible.minY + pad, min(visible.maxY - h - pad, rawY))
        return NSRect(x: clampedX, y: clampedY, width: cardWidth, height: h)
    }

    func syncWithState() {
        let activeCards = OverlayState.shared.cards
        let activeIDs = Set(activeCards.map(\.id))

        // Close & remove panels for dismissed or expired cards
        for (id, panel) in panels where !activeIDs.contains(id) {
            panel.delegate = nil
            panel.orderOut(nil)
            panels.removeValue(forKey: id)
        }

        guard !activeCards.isEmpty else { return }

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.screens.first
            ?? NSScreen.main
        guard let screen = targetScreen else { return }

        // Spawn a new independent draggable panel for each newly added card
        for card in activeCards where panels[card.id] == nil {
            let frame = nextWhiteboardFrame(for: card, on: screen)
            let newPanel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            newPanel.isFloatingPanel = true
            newPanel.level = .floating
            newPanel.isOpaque = false
            newPanel.backgroundColor = .clear
            newPanel.hasShadow = false
            newPanel.isMovableByWindowBackground = true
            newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            newPanel.hidesOnDeactivate = false
            newPanel.delegate = self

            let hosting = NSHostingView(
                rootView: SingleDoodleCardWindowView(cardID: card.id, state: OverlayState.shared)
            )
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            hosting.layer?.isOpaque = false
            newPanel.contentView = hosting
            newPanel.orderFrontRegardless()
            panels[card.id] = newPanel
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        savePreferredOrigin(win.frame.origin)
    }
}

private extension DoodleCard.Accent {
    var gradient: [Color] {
        switch self {
        case .aurora: return [Color(red: 0.08, green: 0.72, blue: 1.00), Color(red: 0.42, green: 0.46, blue: 1.00)]
        case .coral:  return [Color(red: 1.00, green: 0.34, blue: 0.48), Color(red: 1.00, green: 0.58, blue: 0.32)]
        case .mint:   return [Color(red: 0.08, green: 0.84, blue: 0.68), Color(red: 0.14, green: 0.68, blue: 0.96)]
        case .amber:  return [Color(red: 1.00, green: 0.66, blue: 0.16), Color(red: 0.98, green: 0.46, blue: 0.24)]
        case .violet: return [Color(red: 0.62, green: 0.38, blue: 1.00), Color(red: 0.90, green: 0.36, blue: 0.82)]
        }
    }

    var primary: Color { gradient[0] }
}

private struct SingleDoodleCardWindowView: View {
    let cardID: UUID
    @ObservedObject var state: OverlayState

    var body: some View {
        if let card = state.cards.first(where: { $0.id == cardID }) {
            DoodleInteractiveCardView(
                card: card,
                onPin: { state.togglePinCard(id: card.id) },
                onDismiss: {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        state.dismissCard(id: card.id)
                    }
                },
                onHover: { hovering in
                    state.setCardHovered(id: card.id, hovering: hovering)
                }
            )
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.clear)
        } else {
            Color.clear
        }
    }
}

@MainActor
private final class CardCopyAnim: ObservableObject {
    @Published var copied: Bool = false
}

/// Slightly imperfect hand-drawn marker outline with gentle organic wobble.
private struct SketchCardFrameShape: Shape {
    let seed: Double

    func path(in rect: CGRect) -> Path {
        let inset = rect.insetBy(dx: 2.5, dy: 2.5)
        let r: CGFloat = 18
        var path = Path()
        let stepsPerEdge = 10

        func wobble(_ i: Int, _ edge: Int) -> CGFloat {
            let v = sin(Double(i) * 1.9 + Double(edge) * 2.7 + seed)
            return CGFloat(v) * 1.15
        }

        path.move(to: CGPoint(x: inset.minX + r, y: inset.minY))
        for i in 1...stepsPerEdge {
            let t = CGFloat(i) / CGFloat(stepsPerEdge)
            let x = inset.minX + r + t * (inset.width - 2 * r)
            path.addLine(to: CGPoint(x: x, y: inset.minY + wobble(i, 0)))
        }
        path.addQuadCurve(
            to: CGPoint(x: inset.maxX, y: inset.minY + r),
            control: CGPoint(x: inset.maxX + 1.0, y: inset.minY - 0.8)
        )
        for i in 1...stepsPerEdge {
            let t = CGFloat(i) / CGFloat(stepsPerEdge)
            let y = inset.minY + r + t * (inset.height - 2 * r)
            path.addLine(to: CGPoint(x: inset.maxX + wobble(i, 1), y: y))
        }
        path.addQuadCurve(
            to: CGPoint(x: inset.maxX - r, y: inset.maxY),
            control: CGPoint(x: inset.maxX + 0.8, y: inset.maxY + 1.0)
        )
        for i in 1...stepsPerEdge {
            let t = CGFloat(i) / CGFloat(stepsPerEdge)
            let x = inset.maxX - r - t * (inset.width - 2 * r)
            path.addLine(to: CGPoint(x: x, y: inset.maxY + wobble(i, 2)))
        }
        path.addQuadCurve(
            to: CGPoint(x: inset.minX, y: inset.maxY - r),
            control: CGPoint(x: inset.minX - 1.0, y: inset.maxY + 0.8)
        )
        for i in 1...stepsPerEdge {
            let t = CGFloat(i) / CGFloat(stepsPerEdge)
            let y = inset.maxY - r - t * (inset.height - 2 * r)
            path.addLine(to: CGPoint(x: inset.minX + wobble(i, 3), y: y))
        }
        path.addQuadCurve(
            to: CGPoint(x: inset.minX + r, y: inset.minY),
            control: CGPoint(x: inset.minX - 0.8, y: inset.minY - 1.0)
        )
        return path
    }
}

/// Hand-drawn wavy divider line under the card header.
private struct SketchWavyDivider: Shape {
    let seed: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midY = rect.midY
        let steps = 28
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let x = rect.minX + CGFloat(t) * rect.width
            let y = midY + CGFloat(sin(t * 22.0 + seed) * 1.1)
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
            else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

private struct DoodleInteractiveCardView: View {
    let card: DoodleCard
    let onPin: () -> Void
    let onDismiss: () -> Void
    let onHover: (Bool) -> Void
    @StateObject private var copyAnim = CardCopyAnim()

    private var formattedContent: AttributedString {
        if let attr = try? AttributedString(
            markdown: card.content,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return attr
        }
        return AttributedString(card.content)
    }

    private var needsScroll: Bool {
        card.content.count > 160 || card.content.filter({ $0 == "\n" }).count >= 5
    }

    private var cardSeed: Double {
        Double(abs(card.id.hashValue % 100)) * 0.37
    }

    private var cardTilt: Double {
        switch abs(card.id.hashValue % 4) {
        case 0: return -1.6
        case 1: return 1.3
        case 2: return -1.0
        default: return 1.7
        }
    }

    var body: some View {
        let colors = card.accent.gradient
        let ink = card.accent.primary
        VStack(alignment: .leading, spacing: 0) {
            // Card Header with highlighter marker swatch + doodle controls (drag anywhere!)
            HStack(spacing: 7) {
                Image(systemName: "scribble.variable")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(ink)

                Text(card.title)
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundColor(.primary.opacity(0.92))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(ink.opacity(0.18))
                            .rotationEffect(.degrees(-1.2))
                    )

                if card.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(ink)
                }

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(card.content, forType: .string)
                    copyAnim.copied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        copyAnim.copied = false
                    }
                } label: {
                    Image(systemName: copyAnim.copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(copyAnim.copied ? .green : .primary.opacity(0.66))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.55))
                        .overlay(Circle().strokeBorder(ink.opacity(0.35), lineWidth: 1.0))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("复制内容")

                Button(action: onPin) {
                    Image(systemName: card.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(card.isPinned ? .white : .primary.opacity(0.66))
                        .frame(width: 22, height: 22)
                        .background(
                            card.isPinned
                                ? LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                                : LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.42)], startPoint: .top, endPoint: .bottom)
                        )
                        .overlay(Circle().strokeBorder(ink.opacity(card.isPinned ? 0.6 : 0.35), lineWidth: 1.0))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(card.isPinned ? "取消固定" : "固定在桌面")

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .heavy))
                        .foregroundColor(.primary.opacity(0.66))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.55))
                        .overlay(Circle().strokeBorder(ink.opacity(0.35), lineWidth: 1.0))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("关闭卡片")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            SketchWavyDivider(seed: cardSeed)
                .stroke(ink.opacity(0.38), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(height: 5)
                .padding(.horizontal, 14)
                .padding(.bottom, 7)

            Group {
                if needsScroll {
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(formattedContent)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .lineSpacing(4.5)
                            .foregroundColor(.primary.opacity(0.90))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 4)
                    }
                    .frame(maxHeight: 220)
                } else {
                    Text(formattedContent)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .lineSpacing(4.5)
                        .foregroundColor(.primary.opacity(0.90))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 11)

            if !card.isPinned {
                TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { context in
                    let elapsed = context.date.timeIntervalSince(card.createdAt)
                    let remaining = card.isHovered ? 1.0 : max(0.0, 1.0 - elapsed / max(1.0, card.ttlSeconds))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ink.opacity(0.14))
                            Capsule()
                                .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * CGFloat(remaining))
                        }
                    }
                    .frame(height: 3.0)
                }
                .frame(height: 3.0)
                .padding(.horizontal, 15)
                .padding(.top, 2)
                .padding(.bottom, 10)
            }
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(
                    LinearGradient(
                        colors: [
                            Color(red: 1.00, green: 0.99, blue: 0.93).opacity(0.84),
                            Color(red: 1.00, green: 0.98, blue: 0.91).opacity(0.76)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            SketchCardFrameShape(seed: cardSeed)
                .stroke(ink.opacity(0.88), style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
        )
        .overlay(
            SketchCardFrameShape(seed: cardSeed + 1.4)
                .stroke(ink.opacity(0.24), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .offset(x: 1.5, y: 1.2)
        )
        .rotationEffect(.degrees(cardTilt))
        .onHover(perform: onHover)
    }
}
