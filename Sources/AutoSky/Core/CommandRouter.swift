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
        }
        return nil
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
