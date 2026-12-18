import Foundation
import AppKit
import ApplicationServices

struct AXInteractiveNode: @unchecked Sendable {
    let id: Int
    let role: String
    let label: String
    let normX: Int
    let normY: Int
    let normRect: CGRect // 0...1000 normalized bounding box (top-left origin)
    let element: AXUIElement
}

/// A model's IDs remain tied to this immutable observation, even if other
/// consumers refresh the global overlay cache.
struct AXObservation: @unchecked Sendable {
    let pid: pid_t
    let window: AXUIElement?
    let summary: String
    let nodes: [AXInteractiveNode]
}

final class AccessibilityTreeService {
    static let shared = AccessibilityTreeService()
    private init() {}

    private let cacheLock = NSLock()
    private var cachedNodesById: [Int: AXInteractiveNode] = [:]
    private var cachedNodesList: [AXInteractiveNode] = []
    private var lastCaptureAt: Date = .distantPast
    private var enabledEnhancedPIDs = Set<pid_t>()

    private static let interactiveRoles: Set<String> = [
        kAXButtonRole as String,
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXPopUpButtonRole as String,
        kAXComboBoxRole as String,
        kAXMenuItemRole as String,
        kAXMenuButtonRole as String,
        "AXLink",
        "AXTab",
        "AXSearchField",
        "AXToolbarButton"
    ]

    /// Container roles worth traversing deeply (especially AXWebArea for Chrome/Firefox/Safari web pages).
    private static let containerRoles: Set<String> = [
        "AXApplication",
        "AXWebArea",
        "AXGroup",
        "AXSplitGroup",
        "AXTabGroup",
        "AXScrollArea",
        "AXToolbar",
        "AXPopover",
        "AXDialog",
        "AXAlert",
        "AXList",
        "AXOutline",
        "AXTable",
        "AXRow",
        "AXCell",
        "AXHeading",
        "AXGenericElement",
        "AXLandmarkMain",
        "AXLandmarkNavigation",
        "AXLandmarkSearch",
        "AXLandmarkBanner",
        "AXSection",
        "AXWindow",
        "AXSheet"
    ]

    func latestTaggedElements() -> [AXInteractiveNode] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        // Only draw tags if captured within the last 8 seconds so stale tags never appear on new windows
        guard Date().timeIntervalSince(lastCaptureAt) < 8.0 else { return [] }
        return cachedNodesList
    }

    func element(forId id: Int) -> AXInteractiveNode? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedNodesById[id]
    }

    /// Re-queries the live macOS Accessibility frame of a tagged element at dispatch time
    /// for sub-pixel click accuracy with zero quantization or scroll drift.
    func liveScreenPoint(forId id: Int) -> CGPoint? {
        guard let node = element(forId: id),
              let frame = frameOf(node.element),
              frame.width >= 2, frame.height >= 2 else {
            return nil
        }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    func liveScreenRect(forId id: Int) -> CGRect? {
        guard let node = element(forId: id),
              let frame = frameOf(node.element),
              frame.width >= 2, frame.height >= 2 else {
            return nil
        }
        return frame
    }

    /// Fast (<200ms) extraction of interactive UI elements in the frontmost app window (including
    /// Chrome/Firefox/Safari web DOM via AXEnhancedUserInterface), assigning Set-of-Mark IDs [1..N].
    func captureFrontmostSummary(
        screenSize: CGSize,
        screenOrigin: CGPoint = .zero,
        pixelImageSize: CGSize? = nil,
        targetApp: NSRunningApplication? = nil,
        maxElements: Int = 100
    ) -> String {
        captureFrontmostObservation(screenSize: screenSize, screenOrigin: screenOrigin,
                                    pixelImageSize: pixelImageSize, targetApp: targetApp,
                                    maxElements: maxElements)?.summary ?? ""
    }

    func captureFrontmostObservation(
        screenSize: CGSize,
        screenOrigin: CGPoint = .zero,
        pixelImageSize: CGSize? = nil,
        targetApp: NSRunningApplication? = nil,
        maxElements: Int = 100
    ) -> AXObservation? {
        guard AXIsProcessTrusted() else { return nil }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let frontApp: NSRunningApplication?
        if let explicit = targetApp, !explicit.isTerminated, explicit.processIdentifier != currentPID {
            frontApp = explicit
        } else if let wsFront = NSWorkspace.shared.frontmostApplication, wsFront.processIdentifier != currentPID {
            frontApp = wsFront
        } else {
            frontApp = nil
        }
        guard let frontApp = frontApp else { return nil }

        let appName = frontApp.localizedName ?? "Unknown"
        let pid = frontApp.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.07)

        // Enable AXEnhancedUserInterface once per Chromium/Firefox/Electron process so web DOM links are exposed!
        enableBrowserAccessibilityIfNeeded(appElement: appElement, pid: pid)

        var roots: [AXUIElement] = []
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let allWins = windowsRef as? [AXUIElement], !allWins.isEmpty {
            // Traverse up to 3 frontmost windows (captures popovers/dialogs/permission sheets first)
            roots.append(contentsOf: allWins.prefix(3))
        }
        var focusedWindowRef: CFTypeRef?
        let focusedWindow: AXUIElement?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
           let winRef = focusedWindowRef {
            let fw = (winRef as! AXUIElement)
            focusedWindow = fw
            if roots.isEmpty { roots.append(fw) }
        } else {
            focusedWindow = nil
            if roots.isEmpty { roots.append(appElement) }
        }

        var nodes: [AXInteractiveNode] = []
        nodes.reserveCapacity(maxElements)
        var seenKeys = Set<String>()
        let deadline = Date().addingTimeInterval(0.24) // bounded background traversal

        for root in roots {
            if nodes.count >= maxElements || Date() > deadline { break }
            traverse(
                element: root,
                depth: 0,
                maxDepth: 22,
                screenSize: screenSize,
                screenOrigin: screenOrigin,
                maxElements: maxElements,
                deadline: deadline,
                nodes: &nodes,
                seenKeys: &seenKeys
            )
        }

        // Prioritize Input fields (search bars / chat text areas) at the front so they are never truncated
        let sortedNodes = nodes.sorted { a, b in
            let aIsInput = (a.role == "Input")
            let bIsInput = (b.role == "Input")
            if aIsInput != bIsInput { return aIsInput }
            return a.id < b.id
        }
        var renumbered: [AXInteractiveNode] = []
        renumbered.reserveCapacity(sortedNodes.count)
        var map: [Int: AXInteractiveNode] = [:]
        map.reserveCapacity(sortedNodes.count)
        for (idx, n) in sortedNodes.enumerated() {
            let newNode = AXInteractiveNode(
                id: idx + 1,
                role: n.role,
                label: n.label,
                normX: n.normX,
                normY: n.normY,
                normRect: n.normRect,
                element: n.element
            )
            renumbered.append(newNode)
            map[newNode.id] = newNode
        }

        cacheLock.lock()
        cachedNodesList = renumbered
        cachedNodesById = map
        lastCaptureAt = Date()
        cacheLock.unlock()

        let items = renumbered.map { node -> String in
            if let pxSize = pixelImageSize, pxSize.width > 1, pxSize.height > 1 {
                let px = Int((Double(node.normX) / 1000.0 * pxSize.width).rounded())
                let py = Int((Double(node.normY) / 1000.0 * pxSize.height).rounded())
                return "[\(node.id)]\(node.role)\"\(node.label)\"@(\(px),\(py))"
            }
            return "[\(node.id)]\(node.role)\"\(node.label)\"@(\(node.normX),\(node.normY))"
        }
        let summary = "前台应用：\(appName) | 可点击编号控件(\(renumbered.count))：" + items.joined(separator: ", ")
        return AXObservation(pid: pid, window: focusedWindow, summary: summary, nodes: renumbered)
    }

    /// Lightweight refresh called from background frame encoding if cache is older than 1.2s,
    /// ensuring Set-of-Mark red badges stay fresh even during continuous live voice streaming!
    func refreshTagsIfStale(screenSize: CGSize) -> [AXInteractiveNode] {
        cacheLock.lock()
        let age = Date().timeIntervalSince(lastCaptureAt)
        let existing = cachedNodesList
        cacheLock.unlock()

        if age < 1.2 {
            return existing
        }
        _ = captureFrontmostSummary(screenSize: screenSize, targetApp: nil, maxElements: 45)
        return latestTaggedElements()
    }

    private func enableBrowserAccessibilityIfNeeded(appElement: AXUIElement, pid: pid_t) {
        cacheLock.lock()
        let alreadyEnabled = enabledEnhancedPIDs.contains(pid)
        if !alreadyEnabled {
            enabledEnhancedPIDs.insert(pid)
        }
        cacheLock.unlock()
        guard !alreadyEnabled else { return }

        // Chromium / Chrome / Electron / Firefox expose full web DOM when AXEnhancedUserInterface = true
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    private func traverse(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        screenSize: CGSize,
        screenOrigin: CGPoint,
        maxElements: Int,
        deadline: Date,
        nodes: inout [AXInteractiveNode],
        seenKeys: inout Set<String>
    ) {
        if depth > maxDepth || nodes.count >= maxElements || Date() > deadline {
            return
        }

        let role = stringAttribute(element, kAXRoleAttribute as String) ?? ""

        if Self.interactiveRoles.contains(role) {
            if let frame = frameOf(element),
               frame.width >= 6, frame.height >= 6,
               frame.width <= screenSize.width * 0.95,
               CGRect(origin: screenOrigin, size: screenSize).contains(CGPoint(x: frame.midX, y: frame.midY)) {
                let rawLabel = bestLabel(of: element)
                if !rawLabel.isEmpty {
                    let sw = max(1.0, screenSize.width)
                    let sh = max(1.0, screenSize.height)
                    let cx = max(0, min(1000, Int((((frame.midX - screenOrigin.x) / sw) * 1000.0).rounded())))
                    let cy = max(0, min(1000, Int((((frame.midY - screenOrigin.y) / sh) * 1000.0).rounded())))
                    let normRect = CGRect(
                        x: max(0, min(1000, ((frame.minX - screenOrigin.x) / sw) * 1000.0)),
                        y: max(0, min(1000, ((frame.minY - screenOrigin.y) / sh) * 1000.0)),
                        width: max(8, min(1000, (frame.width / sw) * 1000.0)),
                        height: max(8, min(1000, (frame.height / sh) * 1000.0))
                    )
                    let shortRole = shortRoleName(role)
                    let cleanLabel = normalizedLabel(rawLabel)
                    let dedupKey = "\(shortRole)|\(cx / 12)|\(cy / 12)"
                    if !seenKeys.contains(dedupKey) {
                        seenKeys.insert(dedupKey)
                        let nextId = nodes.count + 1
                        nodes.append(AXInteractiveNode(
                            id: nextId,
                            role: shortRole,
                            label: cleanLabel,
                            normX: cx,
                            normY: cy,
                            normRect: normRect,
                            element: element
                        ))
                    }
                }
            }
            // Don't recurse inside leaf buttons/links
            if role == "AXLink" || role == (kAXButtonRole as String) || role == (kAXMenuItemRole as String) {
                return
            }
        }

        // Skip non-container leaf elements for speed
        if !role.isEmpty && !Self.containerRoles.contains(role) && !Self.interactiveRoles.contains(role) {
            return
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }

        // Prioritize AXWebArea first when present so web page links/buttons are never starved by toolbar items
        let orderedChildren: [AXUIElement]
        if depth <= 10 && children.count > 1 {
            var webAreas: [AXUIElement] = []
            var others: [AXUIElement] = []
            for child in children.prefix(40) {
                if Date() > deadline { break }
                if stringAttribute(child, kAXRoleAttribute as String) == "AXWebArea" {
                    webAreas.append(child)
                } else {
                    others.append(child)
                }
            }
            orderedChildren = webAreas + others
        } else {
            orderedChildren = Array(children.prefix(36))
        }

        for child in orderedChildren {
            if nodes.count >= maxElements || Date() > deadline { break }
            traverse(
                element: child,
                depth: depth + 1,
                maxDepth: maxDepth,
                screenSize: screenSize,
                screenOrigin: screenOrigin,
                maxElements: maxElements,
                deadline: deadline,
                nodes: &nodes,
                seenKeys: &seenKeys
            )
        }
    }

    private func normalizedLabel(_ raw: String) -> String {
        String(raw.prefix(22)).replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
    }

    /// Resolve a model-selected control against its original native identity.
    /// The current frame may have changed, but a different window, disabled or
    /// covered control, changed label, or replaced element never inherits the ID.
    struct Resolution: Sendable {
        let point: CGPoint?
        let visualCheck: Bool
        let reason: String
        static func rejected(_ reason: String) -> Self {
            Self(point: nil, visualCheck: false, reason: reason)
        }
    }

    func resolve(_ id: Int, in observation: AXObservation, screenSize: CGSize,
                 screenOrigin: CGPoint = .zero, action: ActionType) -> Resolution {
        guard let node = observation.nodes.first(where: { $0.id == id }),
              let originalWindow = observation.window
        else { return .rejected("编号不属于原观察窗口") }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == observation.pid
        else { return .rejected("前台应用已改变") }
        let app = AXUIElementCreateApplication(observation.pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        var focused: CFTypeRef?
        let windowResult = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused)
        guard windowResult == .success, let focused, CFEqual(focused, originalWindow)
        else { return .rejected("窗口身份无法确认 (\(windowResult.rawValue))") }
        guard let role = stringAttribute(node.element, kAXRoleAttribute as String),
              shortRoleName(role) == node.role
        else { return .rejected("控件已失效或类型改变") }
        guard action != .type || node.role == "Input" else { return .rejected("目标并非输入框") }
        guard normalizedLabel(bestLabel(of: node.element)) == node.label
        else { return .rejected("控件名称已改变") }
        guard let rect = frameOf(node.element), rect.width >= 6, rect.height >= 6,
              CGRect(origin: screenOrigin, size: screenSize).contains(CGPoint(x: rect.midX, y: rect.midY))
        else { return .rejected("控件不在屏幕内") }

        var enabled: CFTypeRef?
        if AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &enabled) == .success,
           let enabled, CFEqual(enabled, kCFBooleanFalse) { return .rejected("控件已禁用") }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let norm = CGPoint(x: (point.x - screenOrigin.x) / screenSize.width * 1000,
                           y: (point.y - screenOrigin.y) / screenSize.height * 1000)

        // Some web accessibility providers return the web area, never its
        // leaf element, from AX hit testing. Confirm the live native identity
        // plus a visual patch in that case instead of treating it as a new UI.
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.07)
        for root in [system, app] {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success,
                  let hit else { continue }
            var hitPID: pid_t = 0
            AXUIElementGetPid(hit, &hitPID)
            if hitPID != 0, hitPID != observation.pid { return .rejected("控件被其他应用遮挡") }
            var candidate = hit
            for _ in 0..<6 {
                if CFEqual(candidate, node.element) {
                    return Resolution(point: norm, visualCheck: false, reason: "")
                }
                var parent: CFTypeRef?
                guard AXUIElementCopyAttributeValue(candidate, kAXParentAttribute as CFString, &parent) == .success,
                      let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
                else { break }
                candidate = parent as! AXUIElement
            }
        }
        return Resolution(point: norm, visualCheck: true, reason: "需核对原控件区域")
    }

    func focusedWindowTitle() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "" }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.35)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(ax, attribute as CFString, &ref) == .success,
               let ref, CFGetTypeID(ref) == AXUIElementGetTypeID(),
               let title = stringAttribute(ref as! AXUIElement, kAXTitleAttribute as String),
               !title.isEmpty {
                return title
            }
        }
        return ""
    }

    /// Confirm an unanchored coordinate belongs to the scoped foreground app,
    /// avoiding Dock/menu items or another window outside the requested app.
    func pointBelongsToApp(_ point: CGPoint, pid: pid_t) -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
           let hit {
            var hitPID: pid_t = 0
            if AXUIElementGetPid(hit, &hitPID) == .success, hitPID != 0 {
                return hitPID == pid
            }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
              let rect = frameOf(focused as! AXUIElement)
        else { return false }
        return rect.contains(point)
    }

    func isCloseControl(at point: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let element = hit else { return false }
        if stringAttribute(element, kAXSubroleAttribute as String) == kAXCloseButtonSubrole as String { return true }
        return bestLabel(of: element).range(of: "^(关闭|退出|close|quit)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func stringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func bestLabel(of element: AXUIElement) -> String {
        let candidates = [
            stringAttribute(element, kAXTitleAttribute as String),
            stringAttribute(element, kAXDescriptionAttribute as String),
            stringAttribute(element, "AXPlaceholderValue"),
            stringAttribute(element, kAXValueAttribute as String)
        ]
        for c in candidates {
            if let s = c?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return ""
    }

    private func frameOf(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pRef = posRef, let sRef = sizeRef else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sRef as! AXValue, .cgSize, &sz) else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private func shortRoleName(_ role: String) -> String {
        switch role {
        case "AXButton", "AXToolbarButton": return "Btn"
        case "AXTextField", "AXSearchField", "AXTextArea", "AXComboBox": return "Input"
        case "AXLink": return "Link"
        case "AXTab": return "Tab"
        case "AXMenuItem", "AXMenuButton": return "Menu"
        case "AXCheckBox", "AXRadioButton": return "Toggle"
        case "AXPopUpButton": return "Select"
        default: return "Item"
        }
    }
}
