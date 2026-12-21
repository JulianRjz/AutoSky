import Foundation

enum RealtimePlan {
    static func parse(_ text: String) -> AgentPlan? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "done" || lower == "done." || trimmed == "完成" || trimmed == "已完成" {
            return AgentPlan(
                thought: "任务已完成",
                actions: [AgentDecision(thought: "任务已完成", action: .done, message: "已完成")]
            )
        }

        // Try direct decode first, then extract embedded {...} or [...] JSON after natural spoken text
        var candidates: [String] = [trimmed]
        if let firstObj = trimmed.firstIndex(of: "{"),
           let lastObj = trimmed.lastIndex(of: "}"),
           firstObj <= lastObj {
            candidates.append(String(trimmed[firstObj...lastObj]))
        }
        if let firstArr = trimmed.firstIndex(of: "["),
           let lastArr = trimmed.lastIndex(of: "]"),
           firstArr <= lastArr {
            candidates.append(String(trimmed[firstArr...lastArr]))
        }

        let decoder = JSONDecoder()
        for candidate in candidates {
            let data = Data(candidate.utf8)
            if let plan = try? decoder.decode(AgentPlan.self, from: data), !plan.actions.isEmpty {
                return plan
            }
            if let actions = try? decoder.decode([AgentDecision].self, from: data), !actions.isEmpty {
                return AgentPlan(thought: nil, actions: actions)
            }
            if let one = try? decoder.decode(AgentDecision.self, from: data) {
                return AgentPlan(thought: one.thought, actions: [one])
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let doneVal = obj["done"] {
                let thought = (obj["thought"] as? String) ?? ""
                if let msg = doneVal as? String, !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return AgentPlan(
                        thought: thought.isEmpty ? msg : thought,
                        actions: [AgentDecision(thought: thought, action: .done, message: msg)]
                    )
                } else if (doneVal as? Bool) == true {
                    let msg = thought.isEmpty ? "已完成" : thought
                    return AgentPlan(
                        thought: thought,
                        actions: [AgentDecision(thought: thought, action: .done, message: msg)]
                    )
                }
            }
        }

        // Handle concatenated top-level JSON objects like `{...}{...}` emitted by the model
        let splitObjects = extractTopLevelJSONObjects(from: trimmed)
        if !splitObjects.isEmpty {
            var mergedActions: [AgentDecision] = []
            var latestThought: String? = nil
            var latestPlan: [String]? = nil
            for objStr in splitObjects {
                let data = Data(objStr.utf8)
                if let p = try? decoder.decode(AgentPlan.self, from: data) {
                    if let t = p.thought, !t.isEmpty { latestThought = t }
                    if let pl = p.plan, !pl.isEmpty { latestPlan = pl }
                    mergedActions.append(contentsOf: p.actions)
                } else if let one = try? decoder.decode(AgentDecision.self, from: data) {
                    if !one.thought.isEmpty { latestThought = one.thought }
                    mergedActions.append(one)
                }
            }
            if !mergedActions.isEmpty {
                return AgentPlan(thought: latestThought, plan: latestPlan, actions: mergedActions)
            }
        }

        // Last-resort recovery for truncated JSON (e.g. long text cut off at max_output_tokens):
        // extract all complete action objects inside `"actions":[...`
        if let range = trimmed.range(of: "\"actions\""),
           let bracket = trimmed[range.upperBound...].firstIndex(of: "[") {
            let tail = String(trimmed[trimmed.index(after: bracket)...])
            let actionObjs = extractTopLevelJSONObjects(from: tail)
            let recovered = actionObjs.compactMap { try? decoder.decode(AgentDecision.self, from: Data($0.utf8)) }
            if !recovered.isEmpty {
                return AgentPlan(thought: nil, plan: nil, actions: recovered)
            }
        }
        return nil
    }

    private static func extractTopLevelJSONObjects(from text: String) -> [String] {
        var objects: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var startIdx: String.Index? = nil

        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    if depth == 0 { startIdx = idx }
                    depth += 1
                } else if ch == "}" {
                    if depth > 0 {
                        depth -= 1
                        if depth == 0, let s = startIdx {
                            objects.append(String(text[s...idx]))
                            startIdx = nil
                        }
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return objects
    }
}

@MainActor
final class PlanningDeadline {
    private var timer: Task<Void, Never>?
    func cancel() {
        timer?.cancel()
        timer = nil
    }
    func start(maxSeconds: Int = 0, tick: UInt64 = 1_000_000_000, update: @escaping @MainActor (Int) -> Void) {
        cancel()
        timer = Task { @MainActor in
            var seconds = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: tick) } catch { return }
                guard !Task.isCancelled else { return }
                seconds += 1
                update(seconds)
                if maxSeconds > 0 && seconds >= maxSeconds { return }
            }
        }
    }
}
