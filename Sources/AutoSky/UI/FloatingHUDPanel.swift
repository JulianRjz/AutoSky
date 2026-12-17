import AppKit
import SwiftUI

@MainActor
final class FloatingHUDPanelController {
    static let shared = FloatingHUDPanelController()

    private var panel: NSPanel?
    private let hudVM = FloatingHUDViewModel()

    private init() {}

    func showHUD(onOpenSettings: @escaping () -> Void) {
        if let existing = panel {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let initialSize = hudVM.targetSize(isLiveActive: SkydiveAgentEngine.shared.status.isActive || SkydiveAgentEngine.shared.status == .paused)
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Dock cleanly near top-center like macOS Dynamic Island / Skydive
        let originX = screenFrame.midX - initialSize.width / 2
        let originY = screenFrame.maxY - initialSize.height - 14

        let newPanel = KeyableHUDPanel(
            contentRect: NSRect(x: originX, y: originY, width: initialSize.width, height: initialSize.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.titlebarAppearsTransparent = true
        newPanel.hasShadow = false
        newPanel.isMovableByWindowBackground = true
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = FloatingHUDView(
            vm: hudVM,
            engine: SkydiveAgentEngine.shared,
            speech: SpeechService.shared,
            config: AppConfig.shared,
            onOpenSettings: onOpenSettings,
            onResize: { [weak newPanel] newSize in
                guard let p = newPanel else { return }
                let oldFrame = p.frame
                let centerX = oldFrame.midX
                let topY = oldFrame.maxY

                var nextX = centerX - newSize.width / 2
                var nextY = topY - newSize.height

                let visible = (p.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let pad: CGFloat = 12
                nextX = max(visible.minX + pad, min(visible.maxX - newSize.width - pad, nextX))
                nextY = max(visible.minY + pad, min(visible.maxY - newSize.height - pad, nextY))

                let nextFrame = NSRect(x: nextX, y: nextY, width: newSize.width, height: newSize.height)
                p.setFrame(nextFrame, display: true, animate: true)
            }
        )

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.isOpaque = false
        newPanel.contentView = hostingView
        newPanel.invalidateShadow()
        newPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.panel = newPanel
    }

    func toggleHUD(onOpenSettings: @escaping () -> Void) {
        if let existing = panel {
            if !existing.isVisible {
                existing.makeKeyAndOrderFront(nil)
                hudVM.isExpanded = true
                NSApp.activate(ignoringOtherApps: true)
            } else if !hudVM.isExpanded {
                hudVM.isExpanded = true
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                hudVM.showLogs = false
                hudVM.isExpanded = false
            }
        } else {
            hudVM.isExpanded = true
            showHUD(onOpenSettings: onOpenSettings)
        }
    }
}

final class KeyableHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
