import Foundation

/// Local controller for an explicitly requested, open-ended 2048 session.
/// No DOM access. Unknown themes, ambiguous grids and special goals stay on the model path.
struct TilePolicy {
  struct Board: Equatable {
    let x: Int
    let y: Int
    let side: Int
    let cells: [Int]
  }
  private static let palette = [
    0xcdc1b4, 0xeee4da, 0xede0c8, 0xf2b179, 0xf59563, 0xf67c5f,
    0xf65e3b, 0xedcf72, 0xedcc61, 0xedc850, 0xedc53f, 0xedc22e,
  ]
  static func requestsPlay(_ goal: String) -> Bool {
    let s = goal.lowercased().replacingOccurrences(
      of: #"[\s，,。！、!]"#, with: "", options: .regularExpression)
    return s.range(
      of:
        #"^(请)?(帮我|给我)?(继续|开始|自动)?玩(一下)?(这个|这款)?(2048)?(小游戏|游戏)?(吧)?$|^play(this)?(2048)?(game)?$"#,
      options: .regularExpression) != nil
  }

  static func enabled(goal: String, rules: TaskRules) -> Bool {
    guard rules.mode == .arrows else { return false }
    let compact = goal.lowercased().replacingOccurrences(
      of: #"[\s，,。！、!]"#, with: "", options: .regularExpression)
    guard compact.contains("2048"), compact.contains("玩") || compact.contains("play") else {
      return false
    }
    var rest = compact
    for word in [
      "2048", "帮我", "请", "一下", "这个", "游戏", "开始", "继续", "一直", "自动", "现在", "用", "使", "玩", "上下左右",
      "方向键", "来", "操作", "控制", "play", "with", "the", "arrowkeys", "game",
    ] {
      rest = rest.replacingOccurrences(of: word, with: "")
    }
    return rest.isEmpty
  }

  static func read(_ f: TrackingFrame, near previous: Board? = nil) -> Board? {
    guard f.width >= 128, f.height >= 128 else { return nil }
    // The web renderer uses a darker border and the classic border colour for empty cells.
    return scan(f, border: 0x998b7c, empty: 0xbaad99, near: previous)
      ?? scan(f, border: 0xbbada0, empty: 0xcdc1b4, near: previous)
  }

  private static func scan(_ f: TrackingFrame, border: Int, empty: Int, near previous: Board?) -> Board? {
    var palette = Self.palette
    palette[0] = empty
    let modern = border == 0x998b7c
    if modern {
      palette[1] = 0xece4db
      palette[2] = 0xe8d9ba
      palette[3] = 0xeab37e
      palette[4] = 0xe99568
      palette[5] = 0xe87f64
    }
    return f.pixels.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Board? in
      func diff(_ x: Int, _ y: Int, _ color: Int) -> Int {
        let i = y * f.stride + x * 4
        return abs(Int(buf[i]) - (color & 255)) + abs(Int(buf[i + 1]) - ((color >> 8) & 255))
          + abs(Int(buf[i + 2]) - (color >> 16))
      }
      func gutter(_ x: Int, _ y: Int) -> Bool { diff(x, y, border) < (modern ? 43 : 29) }
      func sample(_ x: Int, _ y: Int, _ side: Int) -> Board? {
        guard x >= 0, y >= 0, y + side <= f.height, x + side <= f.width else { return nil }
        let step = Double(side) * 0.2425
        // Rounded outer corners and antialiasing make the first/last edge unreliable.
        // Require a dark border on both axes and three internal vertical dividers.
        let inset = max(2, side / 36)
        func vertical(_ dx: Int, _ cy: Int) -> Bool {
          (-inset...inset).contains { gutter(min(x + side - 1, max(x, x + dx + $0)), cy) }
        }
        func horizontal(_ cx: Int, _ dy: Int) -> Bool {
          (-inset...inset).contains { gutter(cx, min(y + side - 1, max(y, y + dy + $0))) }
        }
        var cells = [Int]()
        for row in 0..<4 {
          let cy = y + Int(Double(side) * 0.136 + Double(row) * step)
          guard vertical(0, cy), vertical(side - 1, cy),
            (1...3).allSatisfy({ vertical(side * $0 / 4, cy) })
          else { return nil }
          for col in 0..<4 {
            let cx = x + Int(Double(side) * 0.136 + Double(col) * step)
            let offset = Int(step * 0.31)
            guard horizontal(cx, 0), horizontal(cx, side - 1) else { return nil }
            var scores = [Int](repeating: 0, count: palette.count)
            for dx in [-offset, offset] {
              for dy in [-offset, offset] {
                var best = modern ? 62 : 44
                var index = -1
                for (k, color) in palette.enumerated() {
                  let d = diff(cx + dx, cy + dy, color)
                  if d < best {
                    best = d
                    index = k
                  }
                }
                if index >= 0 { scores[index] += 1 }
              }
            }
            guard let rank = scores.firstIndex(where: { $0 >= 3 }) else { return nil }
            cells.append(rank)
          }
        }
        guard cells.filter({ $0 > 0 }).count >= 2, !cells.contains(11) else { return nil }
        return Board(x: x, y: y, side: side, cells: cells)
      }
      // Once located, prefer the same board geometry. Re-scan when it moves.
      if let previous, let board = sample(previous.x, previous.y, previous.side) {
        return board
      }
      var result: Board?
      // A continuous horizontal gutter also crosses the vertical outer frame.
      for y in stride(from: 1, to: f.height, by: 2) {
        var x = 0
        while x < f.width {
          if !gutter(x, y) {
            x += 3
            continue
          }
          var start = x
          while start > 0 && gutter(start - 1, y) { start -= 1 }
          while x < f.width && gutter(x, y) { x += 1 }
          let side = x - start
          guard side >= 128, side <= f.height else { continue }
          if let b = result, abs(start - b.x) < 6, y < b.y + b.side { continue }
          // Use any of the three internal horizontal dividers to infer the top.
          for line in 1...3 {
            let top = y - Int((0.015 + Double(line) * 0.2425) * Double(side))
            // The gutter can span several rows, and the outer rounded frame can
            // shift the inferred origin. Test a small range of plausible offsets.
            let adjustment = max(2, side / 45)
            var candidate: Board?
            for dy in [0, -adjustment, adjustment] {
              for dx in [0, -2, 2] {
                if let board = sample(start + dx, top + dy, side) {
                  candidate = board
                  break
                }
              }
              if candidate != nil { break }
            }
            guard let b = candidate else { continue }
            if result != nil { return nil }
            result = b
            break
          }
        }
      }
      return result
    }
  }

  // Evaluate only moves that actually change the visible board. Ranks are log2(tile).
  private static let directions = ["left", "up", "right", "down"]
  private static let lines = (0..<4).map { direction in
    (0..<4).map { line in
      (0..<4).map { offset -> Int in
        let n = direction >= 2 ? 3 - offset : offset
        return direction % 2 == 0 ? line * 4 + n : n * 4 + line
      }
    }
  }
  static func projected(_ cells: [Int], _ direction: Int) -> [Int]? {
    var next = cells
    for line in lines[direction] {
      let ranks = line.map { cells[$0] }.filter { $0 > 0 }
      var i = 0
      for position in line {
        guard i < ranks.count else {
          next[position] = 0
          continue
        }
        let merge = i + 1 < ranks.count && ranks[i] == ranks[i + 1]
        next[position] = ranks[i] + (merge ? 1 : 0)
        i += merge ? 2 : 1
      }
    }
    return cells == next ? nil : next
  }
  private static func value(_ cells: [Int]) -> Double {
    var score = 0.0
    let weights = [16, 15, 14, 13, 9, 10, 11, 12, 8, 7, 6, 5, 1, 2, 3, 4]
    for i in cells.indices {
      let rank = cells[i]
      if rank == 0 {
        score += 36
        continue
      }
      score += Double(weights[i] * rank * rank) / 5
      if i % 4 < 3 && cells[i + 1] == rank { score += 6 }
      if i < 12 && cells[i + 4] == rank { score += 6 }
    }
    return score
  }
  static func choose(_ board: Board) -> AgentDecision? {
    var best = -Double.infinity
    var key: String?
    for d in 0..<4 {
      guard let next = projected(board.cells, d) else { continue }
      let spaces = next.indices.filter { next[$0] == 0 }
      var total = 0.0
      for index in spaces {
        var spawned = next
        for rank in 1...2 {
          spawned[index] = rank
          let future = (0..<4).compactMap { projected(spawned, $0).map(value) }.max() ?? -10000
          total += future * (rank == 1 ? 0.9 : 0.1)
        }
      }
      let score = value(next) + total / Double(max(1, spaces.count))
      if score > best {
        best = score
        key = directions[d]
      }
    }
    return key.map { AgentDecision(action: .hotkey, keys: [$0]) }
  }
}

extension TilePolicy {
  /// One legal transition plus one newly spawned tile. Reject half-painted animations.
  static func follows(_ old: Board, key: String, new: Board) -> Bool {
    guard let d = directions.firstIndex(of: key), let expected = projected(old.cells, d),
      abs(old.side - new.side) <= 3, abs(old.x - new.x) <= 3, abs(old.y - new.y) <= 3
    else { return false }
    var additions = 0
    for i in expected.indices where expected[i] != new.cells[i] {
      guard expected[i] == 0, (1...2).contains(new.cells[i]) else { return false }
      additions += 1
    }
    return additions == 1
  }

  struct Move {
    let board: Board
    let decision: AgentDecision
  }
  static func move(frame: TrackingFrame, previous: Move?) async -> Move? {
    guard let board = read(frame, near: previous?.board) else { return nil }
    if let previous, let key = previous.decision.keys?.first,
      !follows(previous.board, key: key, new: board)
    {
      return nil
    }
    guard let decision = choose(board) else { return nil }
    return Move(board: board, decision: decision)
  }
}
