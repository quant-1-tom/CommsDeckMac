import Foundation

/// Reply directives handled by the app only for the current Pilot.
struct PilotTaskUpdate: Decodable {
    static let instructions = """
    Maintain Tasks for projects that span turns or involve orbitals. Add a project when work starts and update it when assignments, blockers, or next steps change. Use crew paths in allocations and update them when results arrive. Once you verify completion, set status to done and record the outcome. The app moves it to Completed and preserves it across handovers.
    Put each update on its own line after your reply and before orbital tags. Example:
    [[task: {"id":"release-check","title":"Verify release","detail":"Check the release build","status":"doing","allocations":["Audit: run build checks"],"blockers":"","nextStep":"Review Audit’s results"}]]
    Use a unique ID of letters, numbers, hyphens or underscores for a new project. Reuse the board ID to update it. Omitted fields keep their values. Use [] or an empty string to clear a field. Status is todo, doing, or done. A new task needs a title. Completing a task needs a nonempty outcome.
    """

    let id: String
    let title: String?
    let detail: String?
    let status: TaskStage?
    let allocations: [String]?
    let blockers: String?
    let nextStep: String?
    let outcome: String?

    private static let pattern = try! NSRegularExpression(pattern: #"(?m)^[ \t]*\[\[task:[ \t]*(.*?)[ \t]*\]\][ \t]*$"#)

    static func extract(from text: String) -> (text: String, updates: [Self], invalid: Int) {
        let reply = NSMutableString(string: text)
        let matches = Subagents.tagMatches(pattern, in: text)
        var updates: [Self] = []
        for match in matches {
            let json = (text as NSString).substring(with: match.range(at: 1))
            if let update = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) {
                updates.append(update)
            }
        }
        for match in matches.reversed() { reply.deleteCharacters(in: match.range) }
        return (String(reply).trimmingCharacters(in: .whitespacesAndNewlines), updates, matches.count - updates.count)
    }

    func apply(to tasks: inout [CommsTask], at timestamp: String) -> Bool {
        guard id.range(of: #"\A[A-Za-z0-9_-]{1,100}\z"#, options: .regularExpression) != nil else { return false }
        let index = tasks.firstIndex(where: { $0.id == id })
        var task = index.map { tasks[$0] } ?? CommsTask(
            id: id, title: "", detail: "", holder: Seats.pilot, status: .todo, updated: timestamp
        )
        if let title { task.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let detail { task.detail = detail }
        let wasCompleted = task.status == .done
        if let status { task.status = status }
        if wasCompleted && task.status != .done { task.outcome = nil }
        if let allocations { task.allocations = allocations }
        if let blockers { task.blockers = blockers }
        if let nextStep { task.nextStep = nextStep }
        if let outcome { task.outcome = outcome.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !task.title.isEmpty else { return false }
        if task.status == .done, status == .done || outcome != nil {
            guard !(task.outcome ?? "").isEmpty else { return false }
        }
        if let index {
            if task != tasks[index] {
                task.updated = timestamp
                tasks[index] = task
            }
        } else {
            tasks.insert(task, at: 0)
        }
        return true
    }
}
