import Foundation

/// Adapts Claude Code events to the shared live activity and saved trace.
struct ClaudeTurnActivity {
    private(set) var progress = GrokTurnProgress()
    private var summaries: [String] = []
    private var steps: [TurnStep] = []
    private var stepIndices: [String: Int] = [:]
    private var streamedThinking = false

    mutating func apply(_ line: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        else { return }
        switch object["type"] as? String {
        case "stream_event":
            guard let event = object["event"] as? [String: Any] else { return }
            applyEvent(event)
        case "assistant", "user":
            guard let message = object["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { return }
            for block in blocks { applyBlock(block) }
            if object["type"] as? String == "assistant" { streamedThinking = false }
        default:
            break
        }
    }

    private mutating func applyEvent(_ event: [String: Any]) {
        if let block = event["content_block"] as? [String: Any], block["type"] as? String == "tool_use" {
            applyBlock(block)
        }
        guard let delta = event["delta"] as? [String: Any] else { return }
        switch delta["type"] as? String {
        case "thinking_delta":
            if let text = delta["thinking"] as? String, !text.isEmpty {
                streamedThinking = true
                progress.addReasoning(text)
            }
        case "text_delta":
            progress.markWritingReply()
        default:
            break
        }
    }

    private mutating func applyBlock(_ block: [String: Any]) {
        switch block["type"] as? String {
        case "thinking":
            guard let text = block["thinking"] as? String, !text.isEmpty else { return }
            summaries.append(text)
            if !streamedThinking { progress.addReasoning(text) }
        case "text":
            if let text = block["text"] as? String, !text.isEmpty { progress.markWritingReply() }
        case "tool_use":
            guard let id = block["id"] as? String, stepIndices[id] == nil,
                  let name = block["name"] as? String else { return }
            let label = GrokTurnProgress.describe(tool: name, input: nil)
            stepIndices[id] = steps.count
            steps.append(TurnStep(label: label))
            progress.addStep(activity: label)
        case "tool_result":
            guard let id = block["tool_use_id"] as? String, let index = stepIndices[id] else { return }
            steps[index].outcome = block["is_error"] as? Bool == true ? "failed" : "completed"
        default:
            break
        }
    }

    func trace(seconds: TimeInterval) -> GrokTurnTrace? {
        let reasoning = GrokTurnTrace.redactLinks(summaries.joined(separator: "\n\n"))
        guard !reasoning.isEmpty || !steps.isEmpty else { return nil }
        let limit = GrokTurnTrace.maxReasoningCharacters
        return GrokTurnTrace(
            reasoning: String(reasoning.prefix(limit)),
            isReasoningCut: reasoning.count > limit,
            steps: steps,
            seconds: seconds
        )
    }
}
