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
    private init() {}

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
            imageHeight: cgImage.height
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
