import Foundation

extension VibeCLI {
    func runTurn(prompt: String, rules: String, workspace: URL, policy: AgentToolPolicy,
                 seconds: Int, tokens: Int?, sessionID: String? = nil,
                 cancellation: TurnCancellation? = nil) -> Result<SubagentTurnOutput, SubagentFailure> {
        guard isInstalled else { return .failure(SubagentFailure("The Vibe CLI is missing.")) }

        let files = FileManager.default
        let outputDirectory = files.temporaryDirectory.appendingPathComponent("commsdeck-vibe-\(UUID())", isDirectory: true)
        defer { try? files.removeItem(at: outputDirectory) }
        let rulesFile = outputDirectory.appendingPathComponent("rules.txt")
        do {
            try files.createDirectory(at: outputDirectory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            try rules.write(to: rulesFile, atomically: false, encoding: .utf8)
        } catch {
            return .failure(SubagentFailure("Could not prepare the Vibe turn."))
        }

        var arguments = [
            "--workdir", workspace.path, "--prompt", "--output", "text",
            "--system-prompt-file", rulesFile.path, "--output-dir", outputDirectory.path,
            "--time-limit", String(seconds), "--approval-policy", "accept-edits",
        ]
        if let tokens { arguments += ["--max-tokens", String(tokens)] }
        if let sessionID { arguments += ["--resume", sessionID] }
        if policy.isEnabled(.desktop) { arguments += ["--add-dir", AgentToolPolicy.desktopFolder().path] }

        // A nonempty allowlist keeps configured MCP tools and Vibe's own subagents out.
        var tools = ["todo"]
        if policy.isEnabled(.readFiles) { tools += ["read_file", "grep"] }
        if policy.isEnabled(.editFiles) { tools += ["edit", "write_file"] }
        if policy.isEnabled(.runCommands) { tools.append("bash") }
        if policy.isEnabled(.useWeb) { tools += ["web_search", "web_fetch"] }
        for tool in tools { arguments += ["--enabled-tools", tool] }

        let output = run(arguments, timeout: TimeInterval(seconds) + 5,
                         environment: policy.environment(gitHubBin: GitHubCLI.appOwned().home.appendingPathComponent("bin").path),
                         input: prompt, workingDirectory: workspace, cancellation: cancellation)
        let exportFile = outputDirectory.appendingPathComponent("export.json")
        let report = (try? Data(contentsOf: exportFile)).flatMap { try? JSONDecoder().decode(VibeRunExport.self, from: $0) }
        if output.cancelled || cancellation?.isCancelled == true {
            return .failure(SubagentFailure("The Vibe turn was cancelled.", word: .cancelled))
        }
        if output.timedOut || report?.outcome == "deadline" {
            return .failure(SubagentFailure("Vibe reached its time budget.", word: .timeout))
        }
        if report?.outcome == "token_limit" {
            return .failure(SubagentFailure("Vibe reached its token budget."))
        }
        guard output.status == 0 else {
            // Vibe can print account setup instructions on failure. Keep raw errors out of notes.
            return .failure(SubagentFailure("Vibe exited with status \(output.status). Check the Vibe account and CLI installation."))
        }
        let reply = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return .failure(SubagentFailure("Vibe returned an empty reply.")) }
        return .success(SubagentTurnOutput(text: reply, sessionID: report?.session_id))
    }
}

private struct VibeRunExport: Decodable {
    let outcome: String
    let session_id: String?
}
