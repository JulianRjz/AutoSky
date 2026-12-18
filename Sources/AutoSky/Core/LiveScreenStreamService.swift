import Foundation
import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import ScreenCaptureKit
import UniformTypeIdentifiers
import ImageIO

struct StreamVideoFrame {
    let capturedUptime: TimeInterval
    let timestamp: Date
    let jpegData: Data
    let base64JPEG: String
    let screenSize: CGSize
    let width: Int
    let height: Int
    let isKeyChange: Bool
}

final class LiveScreenStreamService: NSObject, ObservableObject {
    static let shared = LiveScreenStreamService()

    @MainActor @Published var isStreaming: Bool = false
    @MainActor @Published var actualFPS: Double = 0
    @MainActor @Published var emittedFrameCount: Int = 0
    @MainActor @Published var lastFrameAt: Date? = nil

    private let sampleQueue = DispatchQueue(label: "com.autosky.liveScreenStream", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stateLock = NSLock()

    private var stream: SCStream?
    private var activeStreamSignature: (fps: Double, maxDimension: Int, jpegQuality: Double, displayID: CGDirectDisplayID)?
    private var currentScreenSize: CGSize = CGSize(width: 1440, height: 900)
    private var targetJPEGQuality: Double = 0.6
    private var frameBuffer: [StreamVideoFrame] = []
    private let maxBufferSize = 8

    private var lastLumaSignature: [UInt8]?
    private var lastEmitDate: Date = .distantPast
    private var fpsWindowTimestamps: [Date] = []
    private var forceNextFrame: Bool = false

    private var frameHandler: ((StreamVideoFrame) -> Void)?
    var onFrame: ((StreamVideoFrame) -> Void)? {
        get { stateLock.withLock { frameHandler } }
        set { stateLock.withLock { frameHandler = newValue } }
    }

    private override init() {
        super.init()
    }

    func startStreaming(
        fps: Double = 2.0,
        maxDimension: Int = 1280,
        jpegQuality: Double = 0.6,
        displayID: CGDirectDisplayID? = nil
    ) async throws {
        let clampedFPS = max(0.5, min(5.0, fps))
        let requestedDisplayID = displayID ?? CGMainDisplayID()
        let alreadyWarm = stateLock.withLock { () -> Bool in
            guard self.stream != nil, let sig = self.activeStreamSignature else { return false }
            return sig.fps == clampedFPS
                && sig.maxDimension == maxDimension
                && abs(sig.jpegQuality - jpegQuality) < 0.001
                && sig.displayID == requestedDisplayID
        }
        if alreadyWarm { return }

        await stopStreaming()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let targetDisplayID = requestedDisplayID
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
        let targetWidth = max(2, Int((screenSize.width * scale).rounded()) & ~1)
        let targetHeight = max(2, Int((screenSize.height * scale).rounded()) & ~1)

        let config = SCStreamConfiguration()
        config.width = targetWidth
        config.height = targetHeight
        config.minimumFrameInterval = CMTime(value: 100, timescale: CMTimeScale(clampedFPS * 100))
        config.queueDepth = 3
        config.showsCursor = true
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA

        stateLock.withLock {
            currentScreenSize = screenSize
            targetJPEGQuality = jpegQuality
            frameBuffer.removeAll()
            lastLumaSignature = nil
            lastEmitDate = .distantPast
            fpsWindowTimestamps.removeAll()
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        try Task.checkCancellation()
        stateLock.withLock {
            self.stream = newStream
            self.activeStreamSignature = (clampedFPS, maxDimension, jpegQuality, display.displayID)
        }
        do {
            try await newStream.startCapture()
            try Task.checkCancellation()
        } catch {
            stateLock.withLock {
                if self.stream === newStream {
                    self.stream = nil
                    self.activeStreamSignature = nil
                }
            }
            try? await newStream.stopCapture()
            throw error
        }

        await MainActor.run {
            self.isStreaming = true
            self.actualFPS = clampedFPS
            self.emittedFrameCount = 0
            self.lastFrameAt = nil
        }
    }

    func stopStreaming() async {
        let activeStream: SCStream? = stateLock.withLock {
            let s = self.stream
            self.stream = nil
            self.activeStreamSignature = nil
            self.frameBuffer.removeAll()
            self.lastLumaSignature = nil
            return s
        }

        if let activeStream = activeStream {
            try? await activeStream.stopCapture()
        }

        await MainActor.run {
            self.isStreaming = false
            self.actualFPS = 0
        }
    }

    /// Returns up to `count` most recent frames from the continuous live stream ring buffer.
    func latestFrames(count: Int) -> [StreamVideoFrame] {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !frameBuffer.isEmpty else { return [] }
        return Array(frameBuffer.suffix(max(1, count)))
    }

    func requestImmediateFrame() {
        stateLock.lock()
        forceNextFrame = true
        stateLock.unlock()
    }

    /// Waits briefly until at least one fresh frame arrives after `since`, with a timeout fallback.
    func waitForFreshFrame(after since: Date, timeoutSeconds: Double = 0.45) async -> [StreamVideoFrame] {
        requestImmediateFrame()
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if Task.isCancelled { break }
            let frames = latestFrames(count: 3)
            if let newest = frames.last, newest.timestamp > since {
                return frames
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return latestFrames(count: 3)
    }

    private func computeLumaSignature(from pixelBuffer: CVPixelBuffer) -> [UInt8]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard width > 16, height > 16 else { return nil }

        let grid = 16
        var signature = [UInt8]()
        signature.reserveCapacity(grid * grid)
        let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)

        for gy in 0..<grid {
            let y = (gy * height) / grid
            let rowOffset = y * bytesPerRow
            for gx in 0..<grid {
                let x = (gx * width) / grid
                let offset = rowOffset + x * 4
                let b = Int(ptr[offset])
                let g = Int(ptr[offset + 1])
                let r = Int(ptr[offset + 2])
                let luma = (r * 3 + g * 6 + b) / 10
                signature.append(UInt8(max(0, min(255, luma))))
            }
        }
        return signature
    }

    private func isSignificantChange(previous: [UInt8]?, current: [UInt8]?) -> Bool {
        guard let prev = previous, let curr = current, prev.count == curr.count, !prev.isEmpty else {
            return true
        }
        var totalDiff = 0
        var localChangedCells = 0
        for i in 0..<prev.count {
            let d = abs(Int(prev[i]) - Int(curr[i]))
            totalDiff += d
            if d >= 12 {
                localChangedCells += 1
            }
        }
        let avgDiff = Double(totalDiff) / Double(prev.count)
        return avgDiff >= 1.2 || localChangedCells >= 2
    }

    private func encodeJPEG(pixelBuffer: CVPixelBuffer, quality: Double) -> (Data, Int, Int)? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard let rawCGImage = ciContext.createCGImage(ciImage, from: extent) else {
            return nil
        }

        // Use the current authoritative Set-of-Mark element table (never overwrite IDs mid-turn from background queue!)
        let cgImage: CGImage
        if Self.shouldDrawOverlaysOnFrames() {
            let tagged = AccessibilityTreeService.shared.latestTaggedElements()
            cgImage = Self.drawCoordinateGrid(on: rawCGImage, taggedElements: tagged) ?? rawCGImage
        } else {
            cgImage = Self.drawCrosshairOnly(on: rawCGImage) ?? rawCGImage
        }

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
            kCGImageDestinationLossyCompressionQuality: max(0.2, min(0.95, quality))
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return (mutableData as Data, cgImage.width, cgImage.height)
    }

    private static let pointerLock = NSLock()
    private static var lastPointerNormPoint: CGPoint? = nil
    private static var drawOverlaysOnFrames: Bool = true

    static func setDrawOverlaysOnFrames(_ enabled: Bool) {
        pointerLock.lock()
        drawOverlaysOnFrames = enabled
        pointerLock.unlock()
    }

    static func shouldDrawOverlaysOnFrames() -> Bool {
        pointerLock.lock()
        defer { pointerLock.unlock() }
        return drawOverlaysOnFrames
    }

    static func setLastPointerNormPoint(_ point: CGPoint?) {
        pointerLock.lock()
        lastPointerNormPoint = point
        pointerLock.unlock()
    }

    static func getLastPointerNormPoint() -> CGPoint? {
        pointerLock.lock()
        defer { pointerLock.unlock() }
        return lastPointerNormPoint
    }

    static func drawCoordinateGrid(
        on source: CGImage,
        taggedElements: [AXInteractiveNode] = [],
        lastPointerNorm: CGPoint? = LiveScreenStreamService.getLastPointerNormPoint()
    ) -> CGImage? {
        let w = source.width
        let h = source.height
        guard w >= 200, h >= 200 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let widthF = CGFloat(w)
        let heightF = CGFloat(h)

        // Draw original frame (CGContext origin is bottom-left)
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: widthF, height: heightF))

        // Draw subtle dashed grid lines every 100 units (100...900)
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 0.0, green: 0.85, blue: 1.0, alpha: 0.28))
        ctx.setLineWidth(1.0)
        ctx.setLineDash(phase: 0, lengths: [4, 4])

        for step in stride(from: 100, through: 900, by: 100) {
            let frac = CGFloat(step) / 1000.0
            let x = frac * widthF
            // Top-left normalized y -> CGContext bottom-left y
            let y = (1.0 - frac) * heightF

            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: heightF))

            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: widthF, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // Draw crisp top & left edge ruler labels (100...900) using CoreGraphics/AppKit
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let fontSize = max(9.0, min(12.0, widthF / 110.0))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let bgColor = NSColor(calibratedRed: 0, green: 0, blue: 0, alpha: 0.62)

        for step in stride(from: 100, through: 900, by: 100) {
            let frac = CGFloat(step) / 1000.0
            let label = "\(step)" as NSString
            let textSize = label.size(withAttributes: attrs)
            let padX: CGFloat = 3
            let padY: CGFloat = 1

            // Top X-axis ruler badge
            let xCenter = frac * widthF
            let topRect = CGRect(
                x: xCenter - textSize.width / 2 - padX,
                y: heightF - textSize.height - padY * 2 - 2,
                width: textSize.width + padX * 2,
                height: textSize.height + padY * 2
            )
            bgColor.setFill()
            NSBezierPath(roundedRect: topRect, xRadius: 3, yRadius: 3).fill()
            label.draw(at: CGPoint(x: topRect.minX + padX, y: topRect.minY + padY), withAttributes: attrs)

            // Left Y-axis ruler badge (0 at top, 1000 at bottom)
            let yCenter = (1.0 - frac) * heightF
            let leftRect = CGRect(
                x: 2,
                y: yCenter - textSize.height / 2 - padY,
                width: textSize.width + padX * 2,
                height: textSize.height + padY * 2
            )
            bgColor.setFill()
            NSBezierPath(roundedRect: leftRect, xRadius: 3, yRadius: 3).fill()
            label.draw(at: CGPoint(x: leftRect.minX + padX, y: leftRect.minY + padY), withAttributes: attrs)
        }

        // Draw crisp Set-of-Mark red numbered badges [1..N] at each interactive element's top-left corner
        if !taggedElements.isEmpty {
            let tagFontSize = max(9.5, min(11.5, widthF / 105.0))
            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: tagFontSize, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let tagBg = NSColor(calibratedRed: 0.92, green: 0.14, blue: 0.22, alpha: 0.78)
            let boxStroke = NSColor(calibratedRed: 0.95, green: 0.22, blue: 0.28, alpha: 0.35)

            for node in taggedElements {
                let rx = (node.normRect.minX / 1000.0) * widthF
                let rw = (node.normRect.width / 1000.0) * widthF
                let rh = (node.normRect.height / 1000.0) * heightF
                // Convert top-left normRect.maxY to bottom-left CGContext y
                let ry = (1.0 - (node.normRect.maxY / 1000.0)) * heightF

                let elemRect = CGRect(x: rx, y: ry, width: rw, height: rh)
                boxStroke.setStroke()
                let boxPath = NSBezierPath(roundedRect: elemRect, xRadius: 3, yRadius: 3)
                boxPath.lineWidth = 1.0
                boxPath.stroke()

                let tagStr = "\(node.id)" as NSString
                let tSize = tagStr.size(withAttributes: tagAttrs)
                let badgeW = tSize.width + 5
                let badgeH = tSize.height + 2
                let bx = max(2, min(widthF - badgeW - 2, rx))
                let by = max(2, min(heightF - badgeH - 2, ry + rh - badgeH))
                let badgeRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)

                tagBg.setFill()
                NSBezierPath(roundedRect: badgeRect, xRadius: 3, yRadius: 3).fill()
                tagStr.draw(at: CGPoint(x: bx + 2.5, y: by + 1), withAttributes: tagAttrs)
            }
        }

        // Draw crisp red crosshair at the last pointer landing point for closed-loop visual self-correction
        if let normPt = lastPointerNorm {
            let px = max(0, min(widthF, (normPt.x / 1000.0) * widthF))
            let py = max(0, min(heightF, (1.0 - normPt.y / 1000.0) * heightF))
            let radius: CGFloat = max(9.0, min(14.0, widthF / 110.0))
            let arm: CGFloat = radius + 7.0

            ctx.saveGState()
            // White halo underneath for contrast on dark/colored UI
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            ctx.setLineWidth(4.0)
            ctx.strokeEllipse(in: CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2))
            ctx.move(to: CGPoint(x: px - arm, y: py))
            ctx.addLine(to: CGPoint(x: px + arm, y: py))
            ctx.move(to: CGPoint(x: px, y: py - arm))
            ctx.addLine(to: CGPoint(x: px, y: py + arm))
            ctx.strokePath()

            // Crisp red crosshair + inner dot
            ctx.setStrokeColor(CGColor(red: 1.0, green: 0.12, blue: 0.18, alpha: 0.96))
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2))
            ctx.move(to: CGPoint(x: px - arm, y: py))
            ctx.addLine(to: CGPoint(x: px + arm, y: py))
            ctx.move(to: CGPoint(x: px, y: py - arm))
            ctx.addLine(to: CGPoint(x: px, y: py + arm))
            ctx.strokePath()

            ctx.setFillColor(CGColor(red: 1.0, green: 0.12, blue: 0.18, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: px - 2.5, y: py - 2.5, width: 5, height: 5))
            ctx.restoreGState()
        }

        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// Clean screenshot with ONLY the red crosshair at the last click point (for native pixel-grounding models like DSH DeepSeek CUA).
    static func drawCrosshairOnly(
        on source: CGImage,
        lastPointerNorm: CGPoint? = LiveScreenStreamService.getLastPointerNormPoint()
    ) -> CGImage? {
        guard let normPt = lastPointerNorm else { return nil }
        let w = source.width
        let h = source.height
        guard w >= 200, h >= 200 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let widthF = CGFloat(w)
        let heightF = CGFloat(h)
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: widthF, height: heightF))

        let px = max(0, min(widthF, (normPt.x / 1000.0) * widthF))
        let py = max(0, min(heightF, (1.0 - normPt.y / 1000.0) * heightF))
        let radius: CGFloat = max(9.0, min(14.0, widthF / 110.0))
        let arm: CGFloat = radius + 7.0

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
        ctx.setLineWidth(4.0)
        ctx.strokeEllipse(in: CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2))
        ctx.move(to: CGPoint(x: px - arm, y: py))
        ctx.addLine(to: CGPoint(x: px + arm, y: py))
        ctx.move(to: CGPoint(x: px, y: py - arm))
        ctx.addLine(to: CGPoint(x: px, y: py + arm))
        ctx.strokePath()

        ctx.setStrokeColor(CGColor(red: 1.0, green: 0.12, blue: 0.18, alpha: 0.96))
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: CGRect(x: px - radius, y: py - radius, width: radius * 2, height: radius * 2))
        ctx.move(to: CGPoint(x: px - arm, y: py))
        ctx.addLine(to: CGPoint(x: px + arm, y: py))
        ctx.move(to: CGPoint(x: px, y: py - arm))
        ctx.addLine(to: CGPoint(x: px, y: py + arm))
        ctx.strokePath()

        ctx.setFillColor(CGColor(red: 1.0, green: 0.12, blue: 0.18, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: px - 2.5, y: py - 2.5, width: 5, height: 5))
        ctx.restoreGState()

        return ctx.makeImage()
    }
}

extension LiveScreenStreamService: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }

        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let statusRaw = attachments.first?[.status] as? Int,
            let status = SCFrameStatus(rawValue: statusRaw),
            status == .complete
        else {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = Date()
        // Use the display timestamp, so a delayed encoder cannot turn an old image into a fresh one.
        let displayTime = (attachments.first?[.displayTime] as? NSNumber)?.uint64Value ?? 0
        let captured = displayTime > 0
            ? CMClockMakeHostTimeFromSystemUnits(displayTime).seconds
            : LiveFramePump.now
        let signature = computeLumaSignature(from: pixelBuffer)

        stateLock.lock()
        let changed = isSignificantChange(previous: lastLumaSignature, current: signature)
        let heartbeatDue = now.timeIntervalSince(lastEmitDate) >= 0.6
        let forced = forceNextFrame
        let screenSize = currentScreenSize
        let quality = targetJPEGQuality
        if !changed && !heartbeatDue && !forced {
            stateLock.unlock()
            return
        }
        forceNextFrame = false
        lastLumaSignature = signature
        lastEmitDate = now
        stateLock.unlock()

        guard let (jpegData, w, h) = encodeJPEG(pixelBuffer: pixelBuffer, quality: quality) else {
            return
        }

        let frame = StreamVideoFrame(
            capturedUptime: captured,
            timestamp: now,
            jpegData: jpegData,
            base64JPEG: jpegData.base64EncodedString(),
            screenSize: screenSize,
            width: w,
            height: h,
            isKeyChange: changed
        )

        stateLock.lock()
        guard self.stream === stream else { stateLock.unlock(); return }
        frameBuffer.append(frame)
        if frameBuffer.count > maxBufferSize {
            frameBuffer.removeFirst(frameBuffer.count - maxBufferSize)
        }
        fpsWindowTimestamps.append(now)
        let cutoff = now.addingTimeInterval(-3.0)
        fpsWindowTimestamps.removeAll { $0 < cutoff }
        let measuredFPS = Double(fpsWindowTimestamps.count) / 3.0
        let callback = frameHandler
        stateLock.unlock()

        callback?(frame)

        Task { @MainActor in
            self.emittedFrameCount += 1
            self.lastFrameAt = now
            self.actualFPS = max(0.3, (measuredFPS * 10).rounded() / 10)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            self.isStreaming = false
            self.actualFPS = 0
        }
    }
}
