import AppKit
import OSLog
import SwiftUI

@main
struct AutoSkyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var allowExplicitTermination: Bool = false

    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Local diagnostic: never upload, persist pixels, or dispatch input.
        if CommandLine.arguments.contains("--check-tracking") {
            Task {
                let capture = TrackingCapture()
                do {
                    try await capture.start(maxDimension: 1024)
                    try await Task.sleep(nanoseconds: 200_000_000)
                    let first = try await capture.fresh(after: 0)
                    let next = try await capture.fresh(after: first.time)
                    let jpeg = try next.jpeg()
                    print("2048 visible:", TilePolicy.read(next)?.cells ?? [])
                    print("Tracking capture", first.width, first.height, "fresh", next.time > first.time,
                          "jpeg", !jpeg.isEmpty, "mode", AppConfig.shared.engineMode.rawValue)
                } catch {
                    print("Tracking capture failed", error.localizedDescription)
                }
                await capture.stop()
                NSApp.terminate(nil)
            }
            return
        }
        setupMenuBar()
        OverlayWindowController.shared.ensureWindow()

        GlobalHotkeyManager.shared.onEmergencyStop = {
            SkydiveAgentEngine.shared.emergencyStop(reason: "通过快捷键停止")
        }
        GlobalHotkeyManager.shared.onPhysicalMouseOverride = {
            SkydiveAgentEngine.shared.handlePhysicalMouseOverride()
        }
        GlobalHotkeyManager.shared.onToggleHUD = { [weak self] in
            guard let self = self else { return }
            FloatingHUDPanelController.shared.toggleHUD(onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            })
        }
        GlobalHotkeyManager.shared.onToggleVoice = {
            let mode = AppConfig.shared.engineMode
            if mode == .omniRealtime {
                SkydiveAgentEngine.shared.toggleLiveVoiceSession()
            } else {
                SpeechService.shared.toggleContinuousConversation { finalText in
                    SkydiveAgentEngine.shared.submitInstruction(finalText)
                }
            }
        }
        GlobalHotkeyManager.shared.start()

        PermissionsManager.shared.onAccessibilityGranted = {
            GlobalHotkeyManager.shared.start()
        }
        let permissions = PermissionsManager.shared
        permissions.refreshAll()
        let status = "screen=\(permissions.hasScreenRecordingPermission) accessibility=\(permissions.hasAccessibilityPermission) microphone=\(permissions.hasMicrophonePermission) speech=\(permissions.hasSpeechPermission)"
        Logger(subsystem: "com.autosky.macos", category: "permissions").notice("Startup permissions: \(status, privacy: .public)")

        FloatingHUDPanelController.shared.showHUD(onOpenSettings: { [weak self] in
            self?.openSettingsWindow()
        })

        // Open settings automatically on first run if API Key is empty (unless using ChatGPT Plan)
        let needsKey = AppConfig.shared.engineMode != .chatgptPlan
            && AppConfig.shared.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if CommandLine.arguments.contains("--settings") || needsKey {
            openSettingsWindow()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Block accidental Cmd+Q triggered by the agent itself while operating the desktop
        if !Self.allowExplicitTermination && SkydiveAgentEngine.shared.status.isActive {
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        GlobalHotkeyManager.shared.stop()
        SkydiveAgentEngine.shared.emergencyStop(reason: "应用退出")
        CodexPlanStreamClient.shared.shutdown()
        DSHCuaNativeClient.shared.shutdown()
        PiHarnessClient.shared.shutdown()
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AutoSky")
            button.toolTip = "AutoSky - macOS 实时桌面操控助手"
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "显示 / 隐藏悬浮胶囊 (⌘⇧K)", action: #selector(menuToggleHUD), keyEquivalent: "")
        menu.addItem(withTitle: "开启 / 关闭语音对话 (⌥Space)", action: #selector(menuToggleVoice), keyEquivalent: "")
        menu.addItem(withTitle: "紧急停止任务 (⌘⇧Esc)", action: #selector(menuEmergencyStop), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "设置与权限...", action: #selector(menuOpenSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 AutoSky", action: #selector(menuQuit), keyEquivalent: "")

        for menuItem in menu.items {
            menuItem.target = self
        }
        item.menu = menu
        self.statusItem = item
    }

    @objc private func menuToggleHUD() {
        FloatingHUDPanelController.shared.toggleHUD(onOpenSettings: { [weak self] in
            self?.openSettingsWindow()
        })
    }

    @objc private func menuToggleVoice() {
        GlobalHotkeyManager.shared.onToggleVoice?()
    }

    @objc private func menuEmergencyStop() {
        SkydiveAgentEngine.shared.emergencyStop(reason: "通过菜单栏停止")
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuQuit() {
        Self.allowExplicitTermination = true
        NSApp.terminate(nil)
    }

    func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 470),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "AutoSky 设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView())
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.settingsWindow = window
    }
}
