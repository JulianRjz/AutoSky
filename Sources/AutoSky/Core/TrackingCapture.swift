import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Own the pixels rather than retaining ScreenCaptureKit's small IOSurface pool.
struct TrackingFrame: Sendable {
  let time: Double
  let width: Int
  let height: Int
  let stride: Int
  let pixels: Data

  init(time: Double, width: Int, height: Int, stride: Int, pixels: Data) {
    self.time = time
    self.width = width
    self.height = height
    self.stride = stride
    self.pixels = pixels
  }

  init?(_ sample: CMSampleBuffer, time: Double) {
    guard let buffer = sample.imageBuffer,
      CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
      CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
    else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let h = CVPixelBufferGetHeight(buffer)
    self.init(
      time: time, width: CVPixelBufferGetWidth(buffer), height: h, stride: stride,
      pixels: Data(bytes: base, count: h * stride))
  }

  func jpeg() throws -> Data {
    let data = NSMutableData()
    guard let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: [
          .byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue),
        ],
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
      let target = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw ScreenCaptureError.encodingFailed }
    CGImageDestinationAddImage(
      target, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
    guard CGImageDestinationFinalize(target) else { throw ScreenCaptureError.encodingFailed }
    return data as Data
  }
}

/// A capture belongs to one instruction. Old callbacks cannot update another session.
final class TrackingCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var frames: [TrackingFrame] = []
  private var failed = false
  private var stream: SCStream?
  private var filter: SCContentFilter?
  private let config = SCStreamConfiguration()
  private let queue = DispatchQueue(label: "com.autosky.tracking", qos: .userInteractive)
  let displayID: CGDirectDisplayID
  var bounds: CGRect { CGDisplayBounds(displayID) }
  var size: CGSize { bounds.size }

  init(displayID: CGDirectDisplayID = CGMainDisplayID()) {
    self.displayID = displayID
    super.init()
  }

  /// Use the actual on-screen window of the target process. The first normal
  /// window in WindowServer z-order is preferred; its largest display
  /// intersection determines the capture and the coordinate origin.
  static func displayForApp(pid: pid_t?) -> CGDirectDisplayID {
    guard let pid, let windows = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
    ) as? [[String: Any]] else { return CGMainDisplayID() }
    let window = windows.lazy.compactMap { item -> CGRect? in
      guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
        (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
        let dictionary = item[kCGWindowBounds as String] as? [String: Any],
        let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
        rect.width >= 100, rect.height >= 80
      else { return nil }
      return rect
    }.first
    guard let window else { return CGMainDisplayID() }
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
      return CGMainDisplayID()
    }
    var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return CGMainDisplayID() }
    return displays.prefix(Int(count)).max { lhs, rhs in
      let a = window.intersection(CGDisplayBounds(lhs))
      let b = window.intersection(CGDisplayBounds(rhs))
      return (a.isNull ? 0 : a.width * a.height) < (b.isNull ? 0 : b.width * b.height)
    } ?? CGMainDisplayID()
  }

  func start(maxDimension: Int) async throws {
    let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    try Task.checkCancellation()
    guard let display = all.displays.first(where: { $0.displayID == displayID }) else {
      throw ScreenCaptureError.noDisplayFound
    }
    let excluded = all.applications.filter { $0.processID == getpid() }
    let filter = SCContentFilter(
      display: display, excludingApplications: excluded, exceptingWindows: [])
    self.filter = filter
    let scale = min(1, CGFloat(min(1280, maxDimension)) / max(size.width, size.height))
    config.width = Int(size.width * scale) & ~1
    config.height = Int(size.height * scale) & ~1
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.queueDepth = 3
    config.showsCursor = false
    let source = SCStream(filter: filter, configuration: config, delegate: self)
    stream = source
    try source.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    try await source.startCapture()
  }

  func stop() async {
    try? await stream?.stopCapture()
    stream = nil
    lock.withLock { frames.removeAll() }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    lock.withLock { failed = true }
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid,
      let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]],
      info.first?[.status] as? Int == SCFrameStatus.complete.rawValue
    else { return }
    let stamp = (info.first?[.displayTime] as? NSNumber)?.uint64Value ?? 0
    let time = stamp == 0 ? LiveFramePump.now : CMClockMakeHostTimeFromSystemUnits(stamp).seconds
    if let frame = TrackingFrame(sample, time: time) { append(frame) }
  }

  private func append(_ frame: TrackingFrame) {
    lock.withLock {
      guard frame.time > (frames.last?.time ?? 0) else { return }
      frames.append(frame)
      if frames.count > 24 { frames.removeFirst() }
    }
  }

  var hasStopped: Bool { lock.withLock { failed } }

  func since(_ time: Double) -> [TrackingFrame] {
    lock.withLock { failed ? [] : frames.filter { $0.time > time } }
  }

  // ScreenCaptureKit can stop emitting on a completely static desktop.
  func fresh(after cutoff: Double, maxAge: Double = 0.065) async throws -> TrackingFrame {
    try Task.checkCancellation()
    if let latest = since(max(cutoff, LiveFramePump.now - maxAge)).last { return latest }
    guard let filter, !lock.withLock({ failed }) else { throw ScreenCaptureError.noDisplayFound }
    let start = LiveFramePump.now
    let shot = try await SCScreenshotManager.captureSampleBuffer(
      contentFilter: filter, configuration: config)
    if let frame = TrackingFrame(shot, time: start) { append(frame) }
    guard let latest = since(cutoff).last else { throw ScreenCaptureError.captureFailed("没有可用的新帧") }
    return latest
  }
}

extension TrackingCapture {
  /// Observe the effect of keyDown while keyUp is still pending. Do not sleep a fixed
  /// animation duration if the stream has already delivered a stable new state.
  func afterArrow(_ before: TrackingFrame, sent: Double, move: TilePolicy.Move?) async throws
    -> TrackingFrame
  {
    var seen = sent
    var changed: TrackingFrame?
    let deadline = sent + 0.26
    while LiveFramePump.now < deadline {
      try Task.checkCancellation()
      guard !hasStopped else { throw ScreenCaptureError.captureFailed("屏幕采集已停止") }
      if let frame = since(seen).last {
        seen = frame.time
        if let move, let key = move.decision.keys?.first, let board = TilePolicy.read(frame, near: move.board),
          TilePolicy.follows(move.board, key: key, new: board)
        {
          return frame
        }
        if LocalTracker.changedFraction(changed ?? before, frame) > 0.0005 { changed = frame }
      }
      if move == nil, let changed, LiveFramePump.now - changed.time > 0.045 { break }
      try await Task.sleep(nanoseconds: 8_000_000)
    }
    return try await fresh(after: sent)
  }
}

extension TrackingCapture {
  /// Wait for the first visible response after input. The stream stays running
  /// during dispatch and planning; a static display needs at most one fallback
  /// capture, never one per speculative model request.
  func afterAction(_ before: TrackingFrame, sent: Double, action: AgentDecision) async throws -> TrackingFrame {
    let deadline = LiveFramePump.now + 0.18
    var seen = sent
    var newest: TrackingFrame?
    while LiveFramePump.now < deadline {
      try Task.checkCancellation()
      guard !hasStopped else { throw ScreenCaptureError.captureFailed("屏幕采集已停止") }
      if let frame = since(seen).last {
        seen = frame.time
        newest = frame
        if LocalTracker.changedFraction(before, frame) > 0.0005 ||
          LocalTracker.targetChanged(before, frame, action: action) {
          return frame
        }
      }
      try await Task.sleep(nanoseconds: 12_000_000)
    }
    if let newest, LiveFramePump.now - newest.time < 0.25 { return newest }
    return try await fresh(after: sent, maxAge: 0.25)
  }
}

extension TrackingCapture {
  /// Launch completion may precede a Space animation or browser navigation.
  /// Observe the stream after foreground confirmation and allow motion to settle.
  func afterLaunch(_ before: TrackingFrame, confirmedAt: Double) async throws -> TrackingFrame {
    let deadline = LiveFramePump.now + 1.1
    var latest: TrackingFrame?
    var seen = confirmedAt
    var changedAt: Double?
    while LiveFramePump.now < deadline {
      try Task.checkCancellation()
      guard !hasStopped else { throw ScreenCaptureError.captureFailed("屏幕采集已停止") }
      if let frame = since(seen).last {
        let reference = latest ?? before
        if LocalTracker.changedFraction(reference, frame) > 0.003 {
          changedAt = LiveFramePump.now
        }
        latest = frame
        seen = frame.time
      }
      if let latest, let changedAt, LiveFramePump.now - changedAt >= 0.10,
         LiveFramePump.now - latest.time < 0.35 {
        return latest
      }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    return try await fresh(after: confirmedAt, maxAge: 0.25)
  }
}
