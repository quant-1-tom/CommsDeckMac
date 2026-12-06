import CommsDeckCore
import Foundation

let installCommandChecks: [Check] = [
    Check(name: "Every agent CLI install command is an HTTPS one-liner from its own vendor") {
        let hosts = [
            "claude": "https://claude.ai/",
            "codex": "https://chatgpt.com/",
            "grok": "https://x.ai/",
            "vibe": "https://mistral.ai/",
            "devin": "https://cli.devin.ai/",
            "gravity": "https://antigravity.google/",
        ]
        try expectEqual(Set(CLIInstallCommands.table.keys), Set(hosts.keys), "install table seats")
        for (seat, template) in CLIInstallCommands.table {
            try expect(template.contains("curl -"), "\(seat) downloads with curl")
            try expect(template.contains(hosts[seat]!), "\(seat) downloads from its vendor")
            try expect(!template.contains("http://"), "\(seat) never uses plain http")
            try expect(!template.contains("\n"), "\(seat) is one line")
            try expect(!template.contains("sudo"), "\(seat) never asks for sudo")
        }
        try expectEqual(
            CLIInstallCommands.command(for: "gravity", home: URL(fileURLWithPath: "/tmp")),
            "curl -fsSL https://antigravity.google/cli/install.sh | bash",
            "gravity is one HTTPS curl line from antigravity.google with no sudo"
        )
        try expect(CLIInstallCommands.command(for: "lumo", home: URL(fileURLWithPath: "/tmp")) == nil,
                   "a seat without a known installer has no command")
    },

    Check(name: "Install commands put Codex and Grok in their quoted Comms Deck folders") {
        let home = URL(fileURLWithPath: "/Users/o'k/Library/Application Support/CommsDeck/codex")
        let quoted = "'/Users/o'\\''k/Library/Application Support/CommsDeck/codex'"
        for seat in ["codex", "grok"] {
            let command = try CLIInstallCommands.command(for: seat, home: home)
                .unwrap("\(seat) has a command")
            try expect(!command.contains(CLIInstallCommands.homePlaceholder), "\(seat) placeholder filled")
            try expect(command.contains(quoted + "/bin"), "\(seat) installs into the quoted bin folder")
        }
        let codex = CLIInstallCommands.command(for: "codex", home: home) ?? ""
        try expect(codex.contains("CODEX_HOME=" + quoted + " "), "Codex home is the app's folder")
    },

    Check(name: "The Terminal install script removes itself, shows the command and runs it once") {
        let command = CLIInstallCommands.command(for: "claude", home: URL(fileURLWithPath: "/tmp"))!
        let script = try CLIInstallCommands.terminalScript(name: "Claude", command: command)
            .unwrap("script is built")
        let lines = script.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        try expectEqual(lines.first, "#!/bin/bash", "script starts with bash")
        try expect(lines[1].hasPrefix("rm -f \"$0\""), "script removes itself first")
        try expectEqual(lines.filter { $0 == command }.count, 2, "command is shown and then run")
        try expect(CLIInstallCommands.terminalScript(name: "X", command: "a\nCOMMS_DECK_INSTALL_COMMAND\nb") == nil,
                   "a command that would end the echo is refused")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-install-script-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("check.command")
        try Data(script.utf8).write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-n", file.path]
        try process.run()
        process.waitUntilExit()
        try expectEqual(process.terminationStatus, 0, "bash accepts the script's syntax")
    },
]

private extension Optional {
    func unwrap(_ message: String, file: String = #fileID, line: Int = #line) throws -> Wrapped {
        guard let value = self else { throw CheckFailure(message: "\(message) (\(file):\(line))") }
        return value
    }
}
