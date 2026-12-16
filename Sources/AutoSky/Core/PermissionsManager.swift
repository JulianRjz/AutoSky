import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import AVFoundation
import Speech

@MainActor
final class PermissionsManager: ObservableObject {
    static let shared = PermissionsManager()

    @Published var hasScreenRecordingPermission: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasMicrophonePermission: Bool = false
    @Published var hasSpeechPermission: Bool = false
    @Published var requestedScreenRecordingThisSession: Bool = false

    var onAccessibilityGranted: (() -> Void)?

    private var pollTimer: Timer?
    private var appActiveObserver: NSObjectProtocol?
    private var monitoringCount: Int = 0

    private init() {
        refreshAll()
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    var allCorePermissionsGranted: Bool {
        hasScreenRecordingPermission && hasAccessibilityPermission
    }

    func startMonitoring() {
        monitoringCount += 1
        refreshAll()
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    func stopMonitoring() {
        monitoringCount = max(0, monitoringCount - 1)
        if monitoringCount == 0 {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    func refreshAll() {
        let prevAccessibility = hasAccessibilityPermission

        let newScreen = CGPreflightScreenCaptureAccess()
        let newAccessibility = AXIsProcessTrusted()
        let newMic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let newSpeech = SFSpeechRecognizer.authorizationStatus() == .authorized

        if hasScreenRecordingPermission != newScreen {
            hasScreenRecordingPermission = newScreen
        }
        if hasAccessibilityPermission != newAccessibility {
            hasAccessibilityPermission = newAccessibility
        }
        if hasMicrophonePermission != newMic {
            hasMicrophonePermission = newMic
        }
        if hasSpeechPermission != newSpeech {
            hasSpeechPermission = newSpeech
        }

        if !prevAccessibility && newAccessibility {
            onAccessibilityGranted?()
        }
    }

    func requestScreenRecordingPermission() {
        requestedScreenRecordingThisSession = true
        _ = CGRequestScreenCaptureAccess()
        refreshAll()
    }

    func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refreshAll()
    }

    func requestMicrophoneAndSpeechPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    func openSystemSettings(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func relaunchApp() {
        AppDelegate.allowExplicitTermination = true
        let bundlePath = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.4; open -n \"\(bundlePath)\""]
        try? process.run()
        NSApp.terminate(nil)
    }
}
