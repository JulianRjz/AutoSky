import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import UniformTypeIdentifiers
import ImageIO

struct CapturedScreen {
    let jpegData: Data
    let base64JPEG: String
    let screenSize: CGSize
    let imageWidth: Int
    let imageHeight: Int
    let windowOrigin: CGPoint

    init(
        jpegData: Data,
        base64JPEG: String,
        screenSize: CGSize,
        imageWidth: Int,
        imageHeight: Int,
        windowOrigin: CGPoint = .zero
    ) {
        self.jpegData = jpegData
        self.base64JPEG = base64JPEG
        self.screenSize = screenSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.windowOrigin = windowOrigin
    }
}

enum ScreenCaptureError: LocalizedError {
    case noDisplayFound
    case captureFailed(String)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return "未检测到主显示器。"
        case .captureFailed(let reason):
            return "屏幕捕获失败：\(reason)"
        case .encodingFailed:
            return "截图压缩编码失败。"
        }
    }
}

final class ScreenCaptureService {
    static let shared = ScreenCaptureService()
    private let cacheLock = NSLock()
    private var cachedWindowByPID: [pid_t: SCWindow] = [:]
    private init() {}

    func invalidateWindowCache(for pid: pid_t? = nil) {
        cacheLock.lock()
        if let pid {
            cachedWindowByPID.removeValue(forKey: pid)
        } else {
            cachedWindowByPID.removeAll()
        }
        cacheLock.unlock()
    }

    func captureMainDisplay(maxDimension: Int = 1440, jpegQuality: Double = 0.65, displayID: CGDirectDisplayID? = nil) async throws -> CapturedScreen {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        let targetDisplayID = displayID ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == targetDisplayID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == currentPID }

        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

        let displayBounds = CGDisplayBounds(display.displayID)
        let screenSize = displayBounds.size

        let scale = min(1.0, Double(maxDimension) / max(screenSize.width, screenSize.height))
        let targetWidth = max(1, Int((screenSize.width * scale).rounded()))
        let targetHeight = max(1, Int((screenSize.height * scale).rounded()))

        let config = SCStreamConfiguration()
        config.width = targetWidth
        config.height = targetHeight
        config.showsCursor = true
        config.scalesToFit = true
        config.captureResolution = .nominal

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let annotatedImage: CGImage
        if LiveScreenStreamService.shouldDrawOverlaysOnFrames() {
            let tagged = AccessibilityTreeService.shared.latestTaggedElements()
            annotatedImage = LiveScreenStreamService.drawCoordinateGrid(on: cgImage, taggedElements: tagged) ?? cgImage
        } else {
            annotatedImage = LiveScreenStreamService.drawCrosshairOnly(on: cgImage) ?? cgImage
        }

        guard let jpegData = encodeJPEG(image: annotatedImage, quality: jpegQuality) else {
            throw ScreenCaptureError.encodingFailed
        }

        return CapturedScreen(
            jpegData: jpegData,
            base64JPEG: jpegData.base64EncodedString(),
            screenSize: screenSize,
            imageWidth: cgImage.width,
            imageHeight: cgImage.height,
            windowOrigin: displayBounds.origin
        )
    }

    /// Finds the frontmost capturable normal window (layer 0) belonging to `pid`
    /// and returns its global Quartz bounds (without drop shadow).
    /// Caches the resolved `SCWindow` per PID like DSH CUA caches `windowId`, avoiding a
    /// 100-200ms `SCShareableContent` enumeration on every single step.
    func targetWindowBounds(for pid: pid_t?, forceRefresh: Bool = false) async -> (window: SCWindow, bounds: CGRect)? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if !forceRefresh, let pid, pid != ownPID {
            let cached: SCWindow? = cacheLock.withLock { cachedWindowByPID[pid] }
            if let cached, cached.isOnScreen, cached.frame.width >= 220, cached.frame.height >= 160 {
                return (cached, cached.frame)
            }
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return nil
        }
        let candidates = content.windows.filter { win in
            guard win.isOnScreen,
                  win.windowLayer == 0,
                  let owner = win.owningApplication,
                  owner.processID != ownPID,
                  win.frame.width >= 220,
                  win.frame.height >= 160 else {
                return false
            }
            return true
        }
        if let pid, pid != ownPID {
            if let match = candidates.first(where: { $0.owningApplication?.processID == pid }) {
                cacheLock.withLock { cachedWindowByPID[pid] = match }
                return (match, match.frame)
            } else {
                _ = cacheLock.withLock { cachedWindowByPID.removeValue(forKey: pid) }
            }
        }
        guard let first = candidates.first else { return nil }
        if let ownerPID = first.owningApplication?.processID {
            cacheLock.withLock { cachedWindowByPID[ownerPID] = first }
        }
        return (first, first.frame)
    }

    /// DSH CUA-aligned single-window capture with `ignoreShadowsSingleWindow = true` so
    /// pixel coordinates map 1:1 to `bounds` without shadow margins or full-screen shrink.
    func captureWindow(
        _ window: SCWindow,
        maxDimension: Int = 1440,
        jpegQuality: Double = 0.78,
        drawOverlays: Bool = true
    ) async throws -> CapturedScreen {
        let bounds = window.frame
        let scale = min(1.0, Double(maxDimension) / max(bounds.width, bounds.height))
        let targetWidth = max(2, Int((bounds.width * scale).rounded()) & ~1)
        let targetHeight = max(2, Int((bounds.height * scale).rounded()) & ~1)

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = targetWidth
        config.height = targetHeight
        config.showsCursor = true
        config.scalesToFit = true
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .nominal

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let annotatedImage: CGImage
        if drawOverlays {
            let tagged = AccessibilityTreeService.shared.latestTaggedElements()
            annotatedImage = LiveScreenStreamService.drawCoordinateGrid(on: cgImage, taggedElements: tagged) ?? cgImage
        } else {
            annotatedImage = LiveScreenStreamService.drawCrosshairOnly(on: cgImage) ?? cgImage
        }

        guard let jpegData = encodeJPEG(image: annotatedImage, quality: jpegQuality) else {
            throw ScreenCaptureError.encodingFailed
        }

        return CapturedScreen(
            jpegData: jpegData,
            base64JPEG: jpegData.base64EncodedString(),
            screenSize: bounds.size,
            imageWidth: cgImage.width,
            imageHeight: cgImage.height,
            windowOrigin: bounds.origin
        )
    }

    private func encodeJPEG(image: CGImage, quality: Double) -> Data? {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: max(0.2, min(1.0, quality))
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }
}
