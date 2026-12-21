import Foundation
import AppKit
import CoreGraphics
import QuartzCore
import Carbon.HIToolbox

final class InputController {
    static let shared = InputController()
    static let eventTag: Int64 = 0x4155544F534B59
    private let sink: (CGEvent) -> Void

    init(sink: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.sink = sink
    }

    private func post(_ event: CGEvent?) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        sink(event)
    }

    /// Returns true if the Quartz screen coordinate (top-left origin) lands inside any
    /// visible interactive AutoSky window.
    func isPointInsideOwnWindow(_ cgPoint: CGPoint) -> Bool {
        let check: () -> Bool = {
            guard let app = NSApp else { return false }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
            let nsPoint = NSPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)
            return app.windows.contains { win in
                win.isVisible && !win.ignoresMouseEvents && win.frame.insetBy(dx: -2, dy: -2).contains(nsPoint)
            }
        }
        return Thread.isMainThread ? check() : DispatchQueue.main.sync(execute: check)
    }

    /// Temporarily makes all visible AutoSky windows natively click-through (`ignoresMouseEvents = true`)
    /// so automated mouse events pass straight through the floating ball/HUD to the window behind it.
    @MainActor
    static func withClickThroughOwnWindows<T>(
        overlappingPoints: [CGPoint] = [],
        _ body: () async throws -> T
    ) async rethrows -> T {
        guard let app = NSApp else {
            return try await body()
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        let nsPoints = overlappingPoints.map { NSPoint(x: $0.x, y: primaryHeight - $0.y) }

        var snapshot: [(NSWindow, Bool)] = []
        var overlapsOwnWindow = false
        for win in app.windows where win.isVisible && !win.ignoresMouseEvents {
            snapshot.append((win, win.ignoresMouseEvents))
            if nsPoints.isEmpty || nsPoints.contains(where: { win.frame.insetBy(dx: -4, dy: -4).contains($0) }) {
                overlapsOwnWindow = true
            }
            win.ignoresMouseEvents = true
        }
        if !snapshot.isEmpty {
            CATransaction.flush()
            if overlapsOwnWindow {
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
        }
        defer {
            for (win, wasIgnoring) in snapshot {
                win.ignoresMouseEvents = wasIgnoring
            }
        }
        return try await body()
    }

    func move(to point: CGPoint) {
        guard !Task.isCancelled else { return }
        if let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ) {
            post(event)
        }
    }

    func click(at point: CGPoint) async {
        guard !Task.isCancelled else { return }
        move(to: point)
        try? await Task.sleep(nanoseconds: 35_000_000)

        guard !Task.isCancelled else { return }
        let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        down?.setIntegerValueField(.mouseEventClickState, value: 1)
        let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        up?.setIntegerValueField(.mouseEventClickState, value: 1)
        post(down)
        try? await Task.sleep(nanoseconds: 30_000_000)
        post(up)
    }

    func doubleClick(at point: CGPoint) async {
        guard !Task.isCancelled else { return }
        move(to: point)
        try? await Task.sleep(nanoseconds: 35_000_000)

        guard !Task.isCancelled else { return }
        for clickState in 1...2 {
            guard !Task.isCancelled else { return }
            let down = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDown,
                mouseCursorPosition: point,
                mouseButton: .left
            )
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))

            let up = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseUp,
                mouseCursorPosition: point,
                mouseButton: .left
            )
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))

            post(down)
            try? await Task.sleep(nanoseconds: 25_000_000)
            post(up)
            try? await Task.sleep(nanoseconds: 45_000_000)
        }
    }

    func tripleClick(at point: CGPoint) async {
        guard !Task.isCancelled else { return }
        move(to: point)
        try? await Task.sleep(nanoseconds: 35_000_000)

        guard !Task.isCancelled else { return }
        for clickState in 1...3 {
            guard !Task.isCancelled else { return }
            let down = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDown,
                mouseCursorPosition: point,
                mouseButton: .left
            )
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))

            let up = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseUp,
                mouseCursorPosition: point,
                mouseButton: .left
            )
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))

            post(down)
            try? await Task.sleep(nanoseconds: 22_000_000)
            post(up)
            try? await Task.sleep(nanoseconds: 35_000_000)
        }
    }

    func middleClick(at point: CGPoint) async {
        guard !Task.isCancelled else { return }
        move(to: point)
        try? await Task.sleep(nanoseconds: 35_000_000)

        guard !Task.isCancelled else { return }
        let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseDown,
            mouseCursorPosition: point,
            mouseButton: .center
        )
        let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseUp,
            mouseCursorPosition: point,
            mouseButton: .center
        )
        post(down)
        try? await Task.sleep(nanoseconds: 30_000_000)
        post(up)
    }

    func rightClick(at point: CGPoint) async {
        guard !Task.isCancelled else { return }
        move(to: point)
        try? await Task.sleep(nanoseconds: 35_000_000)

        guard !Task.isCancelled else { return }
        let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .rightMouseDown,
            mouseCursorPosition: point,
            mouseButton: .right
        )
        down?.setIntegerValueField(.mouseEventClickState, value: 1)
        let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .rightMouseUp,
            mouseCursorPosition: point,
            mouseButton: .right
        )
        up?.setIntegerValueField(.mouseEventClickState, value: 1)
        post(down)
        try? await Task.sleep(nanoseconds: 30_000_000)
        post(up)
    }

    func drag(from start: CGPoint, to end: CGPoint) async {
        guard !Task.isCancelled else { return }
        move(to: start)
        try? await Task.sleep(nanoseconds: 40_000_000)

        guard !Task.isCancelled else { return }
        let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: start,
            mouseButton: .left
        )
        post(down)
        try? await Task.sleep(nanoseconds: 50_000_000)

        var releasePoint = start
        let steps = 14
        for i in 1...steps {
            if Task.isCancelled { break }
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )
            let dragEvent = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDragged,
                mouseCursorPosition: p,
                mouseButton: .left
            )
            releasePoint = p
            post(dragEvent)
            try? await Task.sleep(nanoseconds: 16_000_000)
        }

        let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseUp,
            mouseCursorPosition: releasePoint,
            mouseButton: .left
        )
        post(up)
    }

    func scroll(at point: CGPoint?, deltaY: Int) async {
        guard !Task.isCancelled else { return }
        if let point = point {
            move(to: point)
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        guard !Task.isCancelled else { return }
        // Normalize both line-scale values (e.g. -8 / +8) and pixel-scale values (e.g. -300 / +300)
        // into reliable macOS scroll bursts: negative = scroll down, positive = scroll up.
        let sign: Int32 = deltaY >= 0 ? 1 : -1
        let rawAbs = abs(deltaY)
        let totalLines: Int
        if rawAbs == 0 {
            totalLines = 8
        } else if rawAbs > 50 {
            // Model passed pixel-style delta (e.g. 300px) -> map to ~12..24 lines
            totalLines = max(8, min(28, rawAbs / 25))
        } else {
            totalLines = max(4, min(28, rawAbs))
        }

        // Send in smooth multi-tick bursts so Chrome, Safari, Electron, Word, and Finder all scroll reliably.
        let stepLines = 3
        var remaining = totalLines
        while remaining > 0 {
            guard !Task.isCancelled else { return }
            let chunk = Int32(min(stepLines, remaining)) * sign
            remaining -= min(stepLines, remaining)
            if let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 1,
                wheel1: chunk,
                wheel2: 0,
                wheel3: 0
            ) {
                post(event)
            }
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: 18_000_000)
            }
        }
    }

    /// Uses clipboard-assisted paste for reliable CJK / multiline input,
    /// preserving the user's previous clipboard string.
    func typeText(_ text: String) async {
        guard !Task.isCancelled else { return }
        guard !text.isEmpty else { return }

        let shouldUsePaste = text.unicodeScalars.contains { !$0.isASCII } || text.count > 12 || text.contains("\n")
        if shouldUsePaste {
            let previousString: String? = await MainActor.run {
                let pb = NSPasteboard.general
                let old = pb.string(forType: .string)
                pb.clearContents()
                pb.setString(text, forType: .string)
                return old
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
            await pressHotkey(["cmd", "v"])
            try? await Task.sleep(nanoseconds: 140_000_000)
            if let old = previousString {
                await MainActor.run {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(old, forType: .string)
                }
            }
        } else {
            for scalar in text.utf16 {
                guard !Task.isCancelled else { return }
                var char = scalar
                if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                    down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
                    up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
                    post(down)
                    post(up)
                    try? await Task.sleep(nanoseconds: 12_000_000)
                }
            }
        }
    }

    static func supports(_ keys: [String]) -> Bool {
        let names = keys.map(KeyName.canonical)
        let modifiers = ["cmd","command","meta","super","shift","alt","option","opt","ctrl","control","fn"]
        return names.allSatisfy { modifiers.contains($0) || keyCodeMap[$0] != nil }
            && names.contains { keyCodeMap[$0] != nil }
    }

    func pressHotkey(_ rawKeys: [String]) async {
        guard !Task.isCancelled else { return }
        guard Self.supports(rawKeys) else { return }

        var flags: CGEventFlags = []
        var keyCodes: [CGKeyCode] = []

        for raw in rawKeys {
            let key = KeyName.canonical(raw)
            switch key {
            case "cmd", "command", "meta", "super":
                flags.insert(.maskCommand)
            case "shift":
                flags.insert(.maskShift)
            case "alt", "option", "opt":
                flags.insert(.maskAlternate)
            case "ctrl", "control":
                flags.insert(.maskControl)
            case "fn":
                flags.insert(.maskSecondaryFn)
            default:
                if let code = Self.keyCodeMap[key] {
                    keyCodes.append(code)
                }
            }
        }

        guard !keyCodes.isEmpty else { return }

        // If no modifiers and multiple keys (e.g. ["right", "right", "down"]), press them sequentially!
        if flags.isEmpty && keyCodes.count > 1 {
            for (idx, code) in keyCodes.enumerated() {
                guard !Task.isCancelled else { return }
                let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
                let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
                post(down)
                try? await Task.sleep(nanoseconds: 35_000_000)
                post(up)
                if idx < keyCodes.count - 1 {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }
            return
        }

        let keyCode = keyCodes.last!
        let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
        down?.flags = flags
        up?.flags = flags

        post(down)
        try? await Task.sleep(nanoseconds: 35_000_000)
        post(up)
    }

    private static let keyCodeMap: [String: CGKeyCode] = [
        "a": CGKeyCode(kVK_ANSI_A), "b": CGKeyCode(kVK_ANSI_B), "c": CGKeyCode(kVK_ANSI_C),
        "d": CGKeyCode(kVK_ANSI_D), "e": CGKeyCode(kVK_ANSI_E), "f": CGKeyCode(kVK_ANSI_F),
        "g": CGKeyCode(kVK_ANSI_G), "h": CGKeyCode(kVK_ANSI_H), "i": CGKeyCode(kVK_ANSI_I),
        "j": CGKeyCode(kVK_ANSI_J), "k": CGKeyCode(kVK_ANSI_K), "l": CGKeyCode(kVK_ANSI_L),
        "m": CGKeyCode(kVK_ANSI_M), "n": CGKeyCode(kVK_ANSI_N), "o": CGKeyCode(kVK_ANSI_O),
        "p": CGKeyCode(kVK_ANSI_P), "q": CGKeyCode(kVK_ANSI_Q), "r": CGKeyCode(kVK_ANSI_R),
        "s": CGKeyCode(kVK_ANSI_S), "t": CGKeyCode(kVK_ANSI_T), "u": CGKeyCode(kVK_ANSI_U),
        "v": CGKeyCode(kVK_ANSI_V), "w": CGKeyCode(kVK_ANSI_W), "x": CGKeyCode(kVK_ANSI_X),
        "y": CGKeyCode(kVK_ANSI_Y), "z": CGKeyCode(kVK_ANSI_Z),
        "0": CGKeyCode(kVK_ANSI_0), "1": CGKeyCode(kVK_ANSI_1), "2": CGKeyCode(kVK_ANSI_2),
        "3": CGKeyCode(kVK_ANSI_3), "4": CGKeyCode(kVK_ANSI_4), "5": CGKeyCode(kVK_ANSI_5),
        "6": CGKeyCode(kVK_ANSI_6), "7": CGKeyCode(kVK_ANSI_7), "8": CGKeyCode(kVK_ANSI_8),
        "9": CGKeyCode(kVK_ANSI_9),
        "enter": CGKeyCode(kVK_Return), "return": CGKeyCode(kVK_Return),
        "tab": CGKeyCode(kVK_Tab),
        "space": CGKeyCode(kVK_Space),
        "esc": CGKeyCode(kVK_Escape), "escape": CGKeyCode(kVK_Escape),
        "backspace": CGKeyCode(kVK_Delete), "delete": CGKeyCode(kVK_Delete),
        "forwarddelete": CGKeyCode(kVK_ForwardDelete),
        "up": CGKeyCode(kVK_UpArrow), "down": CGKeyCode(kVK_DownArrow),
        "left": CGKeyCode(kVK_LeftArrow), "right": CGKeyCode(kVK_RightArrow),
        "arrowup": CGKeyCode(kVK_UpArrow), "arrowdown": CGKeyCode(kVK_DownArrow),
        "arrowleft": CGKeyCode(kVK_LeftArrow), "arrowright": CGKeyCode(kVK_RightArrow),
        "arrow_up": CGKeyCode(kVK_UpArrow), "arrow_down": CGKeyCode(kVK_DownArrow),
        "arrow_left": CGKeyCode(kVK_LeftArrow), "arrow_right": CGKeyCode(kVK_RightArrow),
        "home": CGKeyCode(kVK_Home), "end": CGKeyCode(kVK_End),
        "pageup": CGKeyCode(kVK_PageUp), "pagedown": CGKeyCode(kVK_PageDown),
        "f1": CGKeyCode(kVK_F1), "f2": CGKeyCode(kVK_F2), "f3": CGKeyCode(kVK_F3),
        "f4": CGKeyCode(kVK_F4), "f5": CGKeyCode(kVK_F5), "f6": CGKeyCode(kVK_F6),
        "f7": CGKeyCode(kVK_F7), "f8": CGKeyCode(kVK_F8), "f9": CGKeyCode(kVK_F9),
        "f10": CGKeyCode(kVK_F10), "f11": CGKeyCode(kVK_F11), "f12": CGKeyCode(kVK_F12),
        "-": CGKeyCode(kVK_ANSI_Minus), "=": CGKeyCode(kVK_ANSI_Equal),
        "[": CGKeyCode(kVK_ANSI_LeftBracket), "]": CGKeyCode(kVK_ANSI_RightBracket),
        ";": CGKeyCode(kVK_ANSI_Semicolon), "'": CGKeyCode(kVK_ANSI_Quote),
        ",": CGKeyCode(kVK_ANSI_Comma), ".": CGKeyCode(kVK_ANSI_Period),
        "/": CGKeyCode(kVK_ANSI_Slash), "\\": CGKeyCode(kVK_ANSI_Backslash),
        "`": CGKeyCode(kVK_ANSI_Grave)
    ]
}
