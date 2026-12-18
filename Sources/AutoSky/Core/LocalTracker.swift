import Foundation

enum LocalTracker {
  // Compare unannotated BGRA pixels. Grid lines, badges and cursor never become tracking targets.
  static func changedFraction(_ a: TrackingFrame, _ b: TrackingFrame) -> Double {
    guard a.width == b.width, a.height == b.height else { return 1 }
    return a.pixels.withUnsafeBytes { (x: UnsafeRawBufferPointer) in
      b.pixels.withUnsafeBytes { (y: UnsafeRawBufferPointer) in
        var changed = 0
        var count = 0
        for row in stride(from: 0, to: a.height, by: 5) {
          for col in stride(from: 0, to: a.width, by: 5) {
            count += 1
            if distance(x, row * a.stride + col * 4, y, row * b.stride + col * 4) > 64 {
              changed += 1
            }
          }
        }
        return Double(changed) / Double(max(count, 1))
      }
    }
  }

  /// Small controls can change without affecting even 0.05% of the full screen.
  static func targetChanged(_ a: TrackingFrame, _ b: TrackingFrame, action: AgentDecision) -> Bool {
    guard let x = action.x, let y = action.y, a.width == b.width, a.height == b.height,
          (0...1000).contains(x), (0...1000).contains(y) else { return false }
    let cx = Int(x * Double(a.width - 1) / 1000)
    let cy = Int(y * Double(a.height - 1) / 1000)
    return a.pixels.withUnsafeBytes { (lhs: UnsafeRawBufferPointer) in
      b.pixels.withUnsafeBytes { (rhs: UnsafeRawBufferPointer) in
        var changes = 0
        var count = 0
        for row in stride(from: max(0, cy - 20), through: min(a.height - 1, cy + 20), by: 2) {
          for col in stride(from: max(0, cx - 40), through: min(a.width - 1, cx + 40), by: 2) {
            count += 1
            if distance(lhs, row * a.stride + col * 4, rhs, row * b.stride + col * 4) > 48 {
              changes += 1
            }
          }
        }
        return count > 0 && Double(changes) / Double(count) > 0.025
      }
    }
  }

  @inline(__always) private static func distance(
    _ a: UnsafeRawBufferPointer, _ i: Int,
    _ b: UnsafeRawBufferPointer, _ j: Int
  ) -> Int {
    abs(Int(a[i]) - Int(b[j])) + abs(Int(a[i + 1]) - Int(b[j + 1]))
      + abs(Int(a[i + 2]) - Int(b[j + 2]))
  }

  /// Follow an immutable source patch through buffered frames, then through any frames
  /// that arrived during matching. Reject ambiguous matches rather than drift to a neighbour.
  static func follow(_ point: CGPoint, from source: TrackingFrame, through frames: [TrackingFrame])
    -> CGPoint?
  {
    guard (0...1000).contains(point.x), (0...1000).contains(point.y) else { return nil }
    let x = min(source.width - 1, Int(point.x * CGFloat(source.width) / 1000))
    let y = min(source.height - 1, Int(point.y * CGFloat(source.height) / 1000))
    var dx = 0
    var dy = 0
    let xs = Array(stride(from: max(-21, -x), through: min(21, source.width - 1 - x), by: 3))
    let ys = Array(stride(from: max(-21, -y), through: min(21, source.height - 1 - y), by: 3))
    let count = xs.count * ys.count
    return source.pixels.withUnsafeBytes { (a: UnsafeRawBufferPointer) -> CGPoint? in
      for frame in frames {
        guard !Task.isCancelled, source.width == frame.width, source.height == frame.height else {
          return nil
        }
        let found = frame.pixels.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> Bool in
          func cost(_ u: Int, _ v: Int, limit: Int) -> Int {
            guard x + u + xs[0] >= 0, x + u + xs.last! < source.width,
              y + v + ys[0] >= 0, y + v + ys.last! < source.height
            else { return Int.max }
            var sum = 0
            for j in ys {
              for i in xs {
                sum += distance(
                  a, (y + j) * source.stride + (x + i) * 4, b,
                  (y + j + v) * frame.stride + (x + i + u) * 4)
              }
              if sum > limit { return Int.max }
            }
            return sum
          }
          if cost(dx, dy, limit: count * 2) <= count * 2 { return true }
          var best = count * 24
          var candidates: [(Int, Int, Int)] = []
          for v in (dy - 16)...(dy + 16) {
            for u in (dx - 16)...(dx + 16) {
              let score = cost(u, v, limit: best + count * 5)
              if score != Int.max {
                best = min(score, best)
                candidates.append((u, v, score))
              }
            }
          }
          guard let match = candidates.min(by: { $0.2 < $1.2 }), match.2 <= best,
            !candidates.contains(where: {
              $0.2 <= best + count * 5 && (abs($0.0 - match.0) > 3 || abs($0.1 - match.1) > 3)
            })
          else { return false }
          dx = match.0
          dy = match.1
          return true
        }
        if !found { return nil }
      }
      return CGPoint(
        x: point.x + CGFloat(dx) * 1000 / CGFloat(source.width),
        y: point.y + CGFloat(dy) * 1000 / CGFloat(source.height))
    }
  }
}
