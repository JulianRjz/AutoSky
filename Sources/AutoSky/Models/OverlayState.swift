import Foundation
import CoreGraphics

struct OverlayAnnotation: Identifiable, Equatable {
    let id = UUID()
    let rect: CGRect?
    let point: CGPoint?
    let endPoint: CGPoint?
    let label: String
    let actionType: ActionType
}

@MainActor
final class OverlayState: ObservableObject {
    static let shared = OverlayState()

    @Published var isSessionActive: Bool = false
    @Published var statusBanner: String = ""
    @Published var activeAnnotation: OverlayAnnotation? = nil
    @Published var pulseCounter: Int = 0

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

    func clearAnnotation() {
        activeAnnotation = nil
    }

    func resetAll() {
        isSessionActive = false
        statusBanner = ""
        activeAnnotation = nil
    }
}
