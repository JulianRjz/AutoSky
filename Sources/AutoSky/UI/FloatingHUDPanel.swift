import AppKit
import SwiftUI

@MainActor
final class FloatingHUDPanelController {
    static let shared = FloatingHUDPanelController()

    private var panel: NSPanel?

    private init() {}

    func showHUD(onOpenSettings: @escaping () -> Void) {
        if let existing = panel {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let initialWidth: CGFloat = 560
        let initialHeight: CGFloat = 112

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let originX = screenFrame.midX - initialWidth / 2
        let originY = screenFrame.minY + 72

        let newPanel = KeyableHUDPanel(
            contentRect: NSRect(x: originX, y: originY, width: initialWidth, height: initialHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = true
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = FloatingHUDView(
            engine: SkydiveAgentEngine.shared,
            speech: SpeechService.shared,
            config: AppConfig.shared,
            onOpenSettings: onOpenSettings,
            onResizeHeight: { [weak newPanel] newHeight in
                guard let p = newPanel else { return }
                var frame = p.frame
                let delta = newHeight - frame.height
                frame.origin.y -= delta
                frame.size.height = newHeight
                p.setFrame(frame, display: true, animate: true)
            }
        )

        newPanel.contentView = NSHostingView(rootView: rootView)
        newPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.panel = newPanel
    }

    func toggleHUD(onOpenSettings: @escaping () -> Void) {
        if let existing = panel, existing.isVisible {
            existing.orderOut(nil)
        } else {
            showHUD(onOpenSettings: onOpenSettings)
        }
    }
}

final class KeyableHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
