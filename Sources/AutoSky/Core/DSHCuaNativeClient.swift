import AppKit
import CoreGraphics
import Foundation

/// Direct stdio JSON-RPC bridge to DSH's official `dsh-cua-native` Swift driver
/// (`deepseek-ai/deepseek-harness/packages/computer-use/cua-macos/native`).
@MainActor
final class DSHCuaNativeClient {
    static let shared = DSHCuaNativeClient()
    private init() {}

    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var nextReqID: Int = 1
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var cachedAppHandles: [pid_t: String] = [:]
    private var permissionDeniedUntil: TimeInterval = 0

    var isAvailable: Bool {
        helperURL() != nil
    }

    private func helperURL() -> URL? {
        if let bundleURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/DSH Computer Use.app/Contents/MacOS/dsh-cua-native") as URL?,
           FileManager.default.isExecutableFile(atPath: bundleURL.path) {
            return bundleURL
        }
        return nil
    }

    func shutdown() {
        let inflight = pending
        pending.removeAll()
        for (_, cont) in inflight {
            cont.resume(throwing: CancellationError())
        }
        output?.readabilityHandler = nil
        output = nil
        input = nil
        if let p = process, p.isRunning {
            p.terminate()
        }
        process = nil
        buffer.removeAll()
        cachedAppHandles.removeAll()
    }

    private func ensureRunning() throws {
        if let p = process, p.isRunning, input != nil { return }
        shutdown()
        guard let url = helperURL() else {
            throw NSError(domain: "DSHCuaNative", code: -1, userInfo: [NSLocalizedDescriptionKey: "dsh-cua-native not bundled"])
        }
        let proc = Process()
        proc.executableURL = url
        let toChild = Pipe()
        let fromChild = Pipe()
        proc.standardInput = toChild
        proc.standardOutput = fromChild
        proc.standardError = FileHandle.nullDevice

        let reader = fromChild.fileHandleForReading
        reader.readabilityHandler = { [weak self, weak proc] handle in
            let data = handle.availableData
            DispatchQueue.main.async {
                guard let self, let proc, self.process === proc else { return }
                if !data.isEmpty { self.consume(data) }
            }
        }
        proc.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async {
                guard let self, self.process === ended else { return }
                self.shutdown()
            }
        }
        try proc.run()
        self.process = proc
        self.input = toChild.fileHandleForWriting
        self.output = reader
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<newline])
            buffer.removeSubrange(...newline)
            guard !line.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = obj["id"] as? String,
                  let cont = pending.removeValue(forKey: id) else {
                continue
            }
            if (obj["ok"] as? Bool) == false || obj["error"] != nil {
                let errDict = obj["error"] as? [String: Any]
                let errCode = errDict?["code"] as? String ?? ""
                let errMsg = errDict?["message"] as? String ?? "dsh-cua-native error"
                if errCode == "PERMISSION_DENIED" {
                    self.permissionDeniedUntil = ProcessInfo.processInfo.systemUptime + 15.0
                }
                cont.resume(throwing: NSError(domain: "DSHCuaNative", code: -2, userInfo: [NSLocalizedDescriptionKey: errMsg, "code": errCode]))
            } else {
                cont.resume(returning: (obj["result"] as? [String: Any]) ?? obj)
            }
        }
    }

    private func call(method: String, params: [String: Any]) async throws -> [String: Any] {
        try ensureRunning()
        guard let input else {
            throw NSError(domain: "DSHCuaNative", code: -3, userInfo: [NSLocalizedDescriptionKey: "dsh-cua-native pipe closed"])
        }
        let reqId = "req-\(nextReqID)"
        nextReqID += 1
        let payload: [String: Any] = ["id": reqId, "method": method, "params": params]
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)

        return try await withCheckedThrowingContinuation { cont in
            pending[reqId] = cont
            do {
                try input.write(contentsOf: data)
            } catch {
                pending.removeValue(forKey: reqId)
                cont.resume(throwing: error)
            }
        }
    }

    // MARK: - Window & App Resolution

    private func resolveWindow(for app: NSRunningApplication, at screenPoint: CGPoint?) async -> (appHandle: String, windowId: String, bounds: CGRect)? {
        guard ProcessInfo.processInfo.systemUptime >= permissionDeniedUntil else { return nil }
        guard let selector = app.bundleIdentifier ?? app.localizedName else { return nil }
        let pid = app.processIdentifier

        var appHandle = cachedAppHandles[pid]
        var windows: [[String: Any]]?

        if let cached = appHandle,
           let winRes = try? await call(method: "listWindows", params: ["appHandle": cached]),
           let list = (winRes["windows"] as? [[String: Any]]) ?? (winRes["result"] as? [[String: Any]]) {
            windows = list
        } else {
            cachedAppHandles.removeValue(forKey: pid)
            guard let appRes = try? await call(method: "getApp", params: ["selector": selector]),
                  let freshHandle = (appRes["appHandle"] as? String) ?? (appRes["handle"] as? String) else {
                return nil
            }
            cachedAppHandles[pid] = freshHandle
            appHandle = freshHandle
            guard let winRes = try? await call(method: "listWindows", params: ["appHandle": freshHandle]),
                  let list = (winRes["windows"] as? [[String: Any]]) ?? (winRes["result"] as? [[String: Any]]) else {
                return nil
            }
            windows = list
        }

        guard let resolvedHandle = appHandle, let windows, !windows.isEmpty else {
            return nil
        }

        struct ParsedWin {
            let id: String
            let bounds: CGRect
            let isOnScreen: Bool
        }
        let parsed: [ParsedWin] = windows.compactMap { w in
            guard let wid = w["windowId"] as? String,
                  let b = w["bounds"] as? [String: Any],
                  let x = b["x"] as? Double, let y = b["y"] as? Double,
                  let width = b["width"] as? Double, let height = b["height"] as? Double,
                  width > 1, height > 1 else { return nil }
            let onScreen = (w["isOnScreen"] as? Bool) ?? true
            return ParsedWin(id: wid, bounds: CGRect(x: x, y: y, width: width, height: height), isOnScreen: onScreen)
        }
        guard !parsed.isEmpty else { return nil }

        if let pt = screenPoint,
           let hit = parsed.first(where: { $0.isOnScreen && $0.bounds.contains(pt) }) {
            return (resolvedHandle, hit.id, hit.bounds)
        }
        if let first = parsed.first(where: { $0.isOnScreen }) ?? parsed.first {
            if let pt = screenPoint, !first.bounds.contains(pt) {
                return nil
            }
            return (resolvedHandle, first.id, first.bounds)
        }
        return nil
    }

    // MARK: - Official DSH CUA Actions

    func click(at screenPoint: CGPoint, app: NSRunningApplication?, button: String = "left", count: Int = 1) async -> Bool {
        guard isAvailable, let app, (count == 1 || count == 2),
              let target = await resolveWindow(for: app, at: screenPoint) else {
            return false
        }
        let localX = max(0, min(target.bounds.width - 1, screenPoint.x - target.bounds.minX))
        let localY = max(0, min(target.bounds.height - 1, screenPoint.y - target.bounds.minY))
        let params: [String: Any] = [
            "appHandle": target.appHandle,
            "windowId": target.windowId,
            "x": localX,
            "y": localY,
            "mouseButton": button,
            "clickCount": count
        ]
        return (try? await call(method: "click", params: params)) != nil
    }

    func drag(from start: CGPoint, to end: CGPoint, app: NSRunningApplication?) async -> Bool {
        guard isAvailable, let app,
              let target = await resolveWindow(for: app, at: start),
              target.bounds.contains(end) else {
            return false
        }
        let params: [String: Any] = [
            "appHandle": target.appHandle,
            "windowId": target.windowId,
            "fromX": max(0, min(target.bounds.width - 1, start.x - target.bounds.minX)),
            "fromY": max(0, min(target.bounds.height - 1, start.y - target.bounds.minY)),
            "toX": max(0, min(target.bounds.width - 1, end.x - target.bounds.minX)),
            "toY": max(0, min(target.bounds.height - 1, end.y - target.bounds.minY)),
            "mouseButton": "left"
        ]
        return (try? await call(method: "drag", params: params)) != nil
    }

    func scroll(at screenPoint: CGPoint, deltaY: Int, app: NSRunningApplication?) async -> Bool {
        guard isAvailable, let app,
              let target = await resolveWindow(for: app, at: screenPoint) else {
            return false
        }
        let lines = max(-10, min(10, deltaY == 0 ? -5 : deltaY))
        let params: [String: Any] = [
            "appHandle": target.appHandle,
            "windowId": target.windowId,
            "x": max(0, min(target.bounds.width - 1, screenPoint.x - target.bounds.minX)),
            "y": max(0, min(target.bounds.height - 1, screenPoint.y - target.bounds.minY)),
            "deltaLinesX": 0,
            "deltaLinesY": lines
        ]
        return (try? await call(method: "scroll", params: params)) != nil
    }
}
