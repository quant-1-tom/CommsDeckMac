import Foundation

/// The fixed word every orbital and suborbital ends its reply with.
public enum ResultWord: String, Codable, CaseIterable, Sendable {
    case passed = "PASSED"
    case failed = "FAILED"
    case timeout = "TIMEOUT"
    case cancelled = "CANCELLED"

    /// The word on the reply's last line, ignoring Markdown and punctuation. Nil when missing.
    public static func parse(_ text: String) -> ResultWord? {
        guard let line = text.split(whereSeparator: \.isNewline).last(where: {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }) else { return nil }
        let word = line.split(whereSeparator: { !$0.isLetter }).last.map(String.init) ?? ""
        return ResultWord(rawValue: word)
    }

    /// What to record. The runner's word wins when it saw a timeout or a cancel; then a failed
    /// run is FAILED; otherwise the reply's own word, or nil when the agent gave none.
    public static func resolve(text: String, succeeded: Bool, runner: ResultWord?) -> ResultWord? {
        if let runner { return runner }
        guard succeeded else { return .failed }
        return parse(text)
    }
}

extension ResultWord {
    /// The runner's word for a failed Codex or Grok turn: their timeout message ends this way.
    static func runnerWord(cancelled: Bool, failure message: String) -> ResultWord? {
        if cancelled { return .cancelled }
        return message.hasSuffix("so the turn was stopped.") ? .timeout : nil
    }
}

extension ResultWord {
    /// The reply rule every orbital and suborbital gets.
    public static let replyRule = "- Keep your final reply to about 5 lines: what changed (file:line), checks run, anything not done. Put longer detail in a file and give its path. End with one result word on its own last line: PASSED, FAILED, TIMEOUT or CANCELLED. The app records TIMEOUT or CANCELLED itself when it stops your turn."

    /// The brief template the pilot uses for orbital tasks.
    public static let briefTemplate = "- Brief each orbital in this shape, one short line each: Goal; Files; Do; Don't; Check (how to verify); Report (about 5 lines plus a file path for detail, ending with PASSED, FAILED, TIMEOUT or CANCELLED)."
}
