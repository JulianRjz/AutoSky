import Foundation
import CoreGraphics

struct OverlayAnnotation: Identifiable, Equatable {
    let id = UUID()
    let rect: CGRect?
    let point: CGPoint?
    let endPoint: CGPoint?
    let label: String
    let actionType: ActionType
    var stepNumber: Int? = nil
}

struct DoodleCard: Identifiable, Equatable {
    enum Accent: String, CaseIterable {
        case aurora
        case coral
        case mint
        case amber
        case violet
    }

    let id = UUID()
    let title: String
    let content: String
    let accent: Accent
    let createdAt: Date
    let ttlSeconds: TimeInterval
    var isPinned: Bool = false
    var isHovered: Bool = false
}

@MainActor
final class OverlayState: ObservableObject {
    static let shared = OverlayState()

    @Published var isSessionActive: Bool = false
    @Published var statusBanner: String = ""
    @Published var activeAnnotation: OverlayAnnotation? = nil
    @Published var annotations: [OverlayAnnotation] = []
    @Published var cards: [DoodleCard] = []
    @Published var pulseCounter: Int = 0

    private var expiryTasks: [UUID: Task<Void, Never>] = [:]
    private var cardExpiryTasks: [UUID: Task<Void, Never>] = [:]
    private var nextAccentIndex: Int = 0

    func showAction(
        point: CGPoint?,
        endPoint: CGPoint? = nil,
        rect: CGRect?,
        label: String,
        actionType: ActionType
    ) {
        activeAnnotation = OverlayAnnotation(
            rect: rect,
            point: point,
            endPoint: endPoint,
            label: label,
            actionType: actionType
        )
        statusBanner = label
        pulseCounter += 1
    }

    /// Adds a persistent Liquid Glass teaching/callout note with optional auto-numbered badge and TTL expiry.
    func addAnnotation(
        point: CGPoint?,
        rect: CGRect?,
        label: String,
        ttlSeconds: TimeInterval = 10.0
    ) {
        if let existingIdx = annotations.firstIndex(where: { $0.label == label }) {
            let old = annotations.remove(at: existingIdx)
            expiryTasks.removeValue(forKey: old.id)?.cancel()
        }
        let nextIndex = annotations.count + 1
        let item = OverlayAnnotation(
            rect: rect,
            point: point,
            endPoint: nil,
            label: label,
            actionType: .annotate,
            stepNumber: nextIndex
        )
        annotations.append(item)
        if annotations.count > 8 {
            let dropped = annotations.removeFirst()
            expiryTasks.removeValue(forKey: dropped.id)?.cancel()
        }
        statusBanner = label
        let id = item.id
        expiryTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(1.0, ttlSeconds) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.expiryTasks.removeValue(forKey: id)
            self.annotations.removeAll { $0.id == id }
        }
    }

    /// Pushes a rich, scrollable multi-card reply onto the floating Liquid Glass card deck.
    func showDoodleReply(_ text: String, title: String? = nil, ttlSeconds: TimeInterval? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let inferredTitle: String = {
            if let title, !title.isEmpty { return title }
            if trimmed.contains("搜索") || trimmed.contains("1.") || trimmed.contains("2.") { return "搜索结果" }
            if trimmed.contains("已完成") || trimmed.contains("已打开") || trimmed.contains("已关闭") || trimmed.contains("已帮你") { return "已完成" }
            return "回答"
        }()

        let accent = DoodleCard.Accent.allCases[nextAccentIndex % DoodleCard.Accent.allCases.count]
        nextAccentIndex += 1
        let adaptiveTTL = ttlSeconds ?? min(30.0, max(10.0, Double(trimmed.count) * 0.06 + 7.0))

        let card = DoodleCard(
            title: inferredTitle,
            content: trimmed,
            accent: accent,
            createdAt: Date(),
            ttlSeconds: adaptiveTTL
        )
        cards.insert(card, at: 0)
        // Keep up to 5 rich cards in the deck; drop oldest unpinned if overflowing.
        while cards.count > 5 {
            if let dropIdx = cards.lastIndex(where: { !$0.isPinned }) {
                let dropped = cards.remove(at: dropIdx)
                cardExpiryTasks.removeValue(forKey: dropped.id)?.cancel()
            } else {
                let dropped = cards.removeLast()
                cardExpiryTasks.removeValue(forKey: dropped.id)?.cancel()
            }
        }
        scheduleCardExpiry(id: card.id, seconds: adaptiveTTL)
        DoodleCardsPanelController.shared.syncWithState()
    }

    private func scheduleCardExpiry(id: UUID, seconds: TimeInterval) {
        cardExpiryTasks.removeValue(forKey: id)?.cancel()
        cardExpiryTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(2.0, seconds) * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard let idx = self.cards.firstIndex(where: { $0.id == id }) else { return }
            if self.cards[idx].isPinned || self.cards[idx].isHovered {
                self.scheduleCardExpiry(id: id, seconds: 4.0)
                return
            }
            self.cardExpiryTasks.removeValue(forKey: id)
            self.cards.remove(at: idx)
            DoodleCardsPanelController.shared.syncWithState()
        }
    }

    func setCardHovered(id: UUID, hovering: Bool) {
        guard let idx = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[idx].isHovered = hovering
        if !hovering && !cards[idx].isPinned {
            scheduleCardExpiry(id: id, seconds: max(5.0, cards[idx].ttlSeconds * 0.45))
        }
    }

    func togglePinCard(id: UUID) {
        guard let idx = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[idx].isPinned.toggle()
        if cards[idx].isPinned {
            cardExpiryTasks.removeValue(forKey: id)?.cancel()
        } else {
            scheduleCardExpiry(id: id, seconds: 8.0)
        }
    }

    func dismissCard(id: UUID) {
        cardExpiryTasks.removeValue(forKey: id)?.cancel()
        cardExpiryTasks.removeValue(forKey: id)
        cards.removeAll { $0.id == id }
        DoodleCardsPanelController.shared.syncWithState()
    }

    func clearCards() {
        for task in cardExpiryTasks.values { task.cancel() }
        cardExpiryTasks.removeAll()
        cards.removeAll()
        DoodleCardsPanelController.shared.syncWithState()
    }

    func clearAnnotation() {
        activeAnnotation = nil
    }

    func clearAnnotations() {
        for task in expiryTasks.values { task.cancel() }
        expiryTasks.removeAll()
        annotations.removeAll()
    }

    /// Ends the active session border & click ripple while letting doodles and the card deck
    /// remain visible until their natural reading TTL expires.
    func endSessionKeepingDoodles() {
        isSessionActive = false
        statusBanner = ""
        activeAnnotation = nil
    }

    func resetAll() {
        isSessionActive = false
        statusBanner = ""
        activeAnnotation = nil
        clearAnnotations()
        clearCards()
    }
}
