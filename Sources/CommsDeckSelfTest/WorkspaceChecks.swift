//
//  WorkspaceChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the folder Grok works in: the default, a chosen folder, a folder that has
//  gone missing, and that Grok's turns run in the chosen folder.
//

import CommsDeckCore
import Foundation

let workspaceChecks: [Check] = [

    Check(name: "workspace: Grok uses its default folder until one is chosen, then the chosen one") {
        try withTemporaryMailbox { mailbox in
            let chosen = mailbox.root.appendingPathComponent("my-project", isDirectory: true)
            try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)

            try expect(AgentWorkspace.isDefaultGrokFolder(root: mailbox.root), "default at first")
            try expectEqual(
                AgentWorkspace.grokFolder(root: mailbox.root),
                AgentWorkspace.defaultGrokFolder(root: mailbox.root),
                "default folder"
            )

            try AgentWorkspace.setGrokFolder(chosen, root: mailbox.root)
            try expect(!AgentWorkspace.isDefaultGrokFolder(root: mailbox.root), "no longer default")
            try expectEqual(
                AgentWorkspace.grokFolder(root: mailbox.root).standardizedFileURL,
                chosen.standardizedFileURL,
                "chosen folder"
            )

            try AgentWorkspace.setGrokFolder(nil, root: mailbox.root)
            try expect(AgentWorkspace.isDefaultGrokFolder(root: mailbox.root), "back to default")
        }
    },

    Check(name: "workspace: a chosen folder that no longer exists falls back to the default") {
        try withTemporaryMailbox { mailbox in
            let gone = mailbox.root.appendingPathComponent("was-here", isDirectory: true)
            try FileManager.default.createDirectory(at: gone, withIntermediateDirectories: true)
            try AgentWorkspace.setGrokFolder(gone, root: mailbox.root)
            try FileManager.default.removeItem(at: gone)
            try expect(AgentWorkspace.isDefaultGrokFolder(root: mailbox.root), "falls back")
        }
    },

    Check(name: "workspace: Grok's turn runs in the chosen folder") {
        try withTemporaryMailbox { mailbox in
            let home = FileManager.default.temporaryDirectory
                .appendingPathComponent("comms-deck-wsfake-\(UUID().uuidString)", isDirectory: true)
            let bin = home.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: home) }
            let script = """
            #!/bin/sh
            printf '%s\\0' "$@" > "$GROK_HOME/last-args"
            echo '{"type":"text","data":"ok"}'
            echo '{"type":"end","stopReason":"end_turn","sessionId":"x"}'
            """
            let executable = bin.appendingPathComponent("grok")
            try script.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

            let project = mailbox.root.appendingPathComponent("project", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try AgentWorkspace.setGrokFolder(project, root: mailbox.root)

            let dispatcher = GrokDispatcher(mailbox: mailbox, cli: GrokCLI(home: home), turnTimeout: 20)
            try expectEqual(
                dispatcher.workspace.standardizedFileURL,
                project.standardizedFileURL,
                "the dispatcher uses the chosen folder"
            )
            try mailbox.send(from: "owner", to: "grok", text: "where are you?")
            dispatcher.processInbox()
            let text = (try? String(contentsOf: home.appendingPathComponent("last-args"), encoding: .utf8)) ?? ""
            try expect(text.contains(project.standardizedFileURL.path), "the CLI was started in the chosen folder: \(text)")
        }
    },
]
