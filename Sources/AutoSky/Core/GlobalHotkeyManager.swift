import Foundation
import AppKit
import Carbon.HIToolbox

@MainActor
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()

    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?

    private var lastEscPressAt: Date = .distantPast

    var onEmergencyStop: (() -> Void)?
    var onToggleHUD: (() -> Void)?
    var onToggleVoice: (() -> Void)?
    var onPhysicalMouseOverride: (() -> Void)?

    private init() {}

    func start() {
        stop()

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyEvent(event)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.handleKeyEvent(event) == true {
                return nil
            }
            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != InputController.eventTag,
                  event.deltaX != 0 || event.deltaY != 0 else { return }
            self?.onPhysicalMouseOverride?()
        }
    }

    func stop() {
        if let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            globalKeyMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
    }

    @discardableResult
    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isCmdShift = flags.contains(.command) && flags.contains(.shift)

        // Cmd + Shift + Esc => Emergency Stop
        if isCmdShift && event.keyCode == UInt16(kVK_Escape) {
            Task { @MainActor in
                self.onEmergencyStop?()
            }
            return true
        }

        // Double-tap Esc within 450ms => Emergency Stop (matches OpenAI Skydive)
        if flags.isEmpty && event.keyCode == UInt16(kVK_Escape) {
            let now = Date()
            if now.timeIntervalSince(lastEscPressAt) <= 0.45 {
                lastEscPressAt = .distantPast
                Task { @MainActor in
                    self.onEmergencyStop?()
                }
                return true
            }
            lastEscPressAt = now
            return false
        }

        // Cmd + Shift + K => Toggle AutoSky Floating HUD
        if isCmdShift && event.keyCode == UInt16(kVK_ANSI_K) {
            Task { @MainActor in
                self.onToggleHUD?()
            }
            return true
        }

        // Option + Space => Toggle hands-free voice conversation (all modes)
        if flags == .option && event.keyCode == UInt16(kVK_Space) {
            Task { @MainActor in
                self.onToggleVoice?()
            }
            return true
        }

        return false
    }
}
