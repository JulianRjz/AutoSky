import Foundation
import AppKit
import ApplicationServices

struct AXInteractiveNode {
    let id: Int
    let role: String
    let label: String
    let normX: Int
    let normY: Int
    let normRect: CGRect // 0...1000 normalized bounding box (top-left origin)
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
        "AXWebArea",
        "AXGroup",
        "AXSplitGroup",
        "AXTabGroup",
        "AXScrollArea",
        "AXToolbar",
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

    /// Fast (<60ms) extraction of interactive UI elements in the frontmost app window (including
    /// Chrome/Firefox/Safari web DOM via AXEnhancedUserInterface), assigning Set-of-Mark IDs [1..N].
    func captureFrontmostSummary(
        screenSize: CGSize,
        targetApp: NSRunningApplication? = nil,
        maxElements: Int = 50
    ) -> String {
        guard AXIsProcessTrusted() else { return "" }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let frontApp: NSRunningApplication?
        if let explicit = targetApp, !explicit.isTerminated, explicit.processIdentifier != currentPID {
            frontApp = explicit
        } else if let wsFront = NSWorkspace.shared.frontmostApplication, wsFront.processIdentifier != currentPID {
            frontApp = wsFront
        } else {
            frontApp = nil
        }
        guard let frontApp = frontApp else { return "" }

        let appName = frontApp.localizedName ?? "Unknown"
        let pid = frontApp.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)

        // Enable AXEnhancedUserInterface once per Chromium/Firefox/Electron process so web DOM links are exposed!
        enableBrowserAccessibilityIfNeeded(appElement: appElement, pid: pid)

        var focusedWindowRef: CFTypeRef?
        let rootElement: AXUIElement
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
           let winRef = focusedWindowRef {
            rootElement = (winRef as! AXUIElement)
        } else {
            rootElement = appElement
        }

        var nodes: [AXInteractiveNode] = []
        nodes.reserveCapacity(maxElements)
        var seenKeys = Set<String>()
        let deadline = Date().addingTimeInterval(0.065) // 65ms strict budget

        traverse(
            element: rootElement,
            depth: 0,
            maxDepth: 18,
            screenSize: screenSize,
            maxElements: maxElements,
            deadline: deadline,
            nodes: &nodes,
            seenKeys: &seenKeys
        )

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
                normRect: n.normRect
            )
            renumbered.append(newNode)
            map[newNode.id] = newNode
        }

        cacheLock.lock()
        cachedNodesList = renumbered
        cachedNodesById = map
        lastCaptureAt = Date()
        cacheLock.unlock()

        guard !renumbered.isEmpty else {
            return "前台应用：\(appName)"
        }

        let items = renumbered.map { "[\($0.id)]\($0.role)\"\($0.label)\"@(\($0.normX),\($0.normY))" }
        return "前台应用：\(appName) | 可点击编号控件(\(renumbered.count))：" + items.joined(separator: ", ")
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
               frame.maxX > 0, frame.maxY > 0,
               frame.minX < screenSize.width, frame.minY < screenSize.height {
                let rawLabel = bestLabel(of: element)
                if !rawLabel.isEmpty {
                    let sw = max(1.0, screenSize.width)
                    let sh = max(1.0, screenSize.height)
                    let cx = max(0, min(1000, Int(((frame.midX / sw) * 1000.0).rounded())))
                    let cy = max(0, min(1000, Int(((frame.midY / sh) * 1000.0).rounded())))
                    let normRect = CGRect(
                        x: max(0, min(1000, (frame.minX / sw) * 1000.0)),
                        y: max(0, min(1000, (frame.minY / sh) * 1000.0)),
                        width: max(8, min(1000, (frame.width / sw) * 1000.0)),
                        height: max(8, min(1000, (frame.height / sh) * 1000.0))
                    )
                    let shortRole = shortRoleName(role)
                    let cleanLabel = String(rawLabel.prefix(22))
                        .replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "\"", with: "'")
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
                            normRect: normRect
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
        if depth <= 6 && children.count > 1 {
            var webAreas: [AXUIElement] = []
            var others: [AXUIElement] = []
            for child in children.prefix(40) {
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
                maxElements: maxElements,
                deadline: deadline,
                nodes: &nodes,
                seenKeys: &seenKeys
            )
        }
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
