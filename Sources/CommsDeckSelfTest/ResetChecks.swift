//
//  ResetChecks.swift
//  CommsDeckSelfTest
//
//  Checks that "Start over" removes exactly its list and keeps sign-ins, tools and anything else.
//

import CommsDeckCore
import Foundation

private func writeFile(_ relative: String, in root: URL) throws {
    let url = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "x".write(to: url, atomically: true, encoding: .utf8)
}

let resetChecks: [Check] = [

    Check(name: "start over: clears messages, switches and workspaces, and keeps sign-ins and tools") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-reset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let cleared = [
            "log/messages.jsonl", "inbox/a.json", "delivered/b.json", "seats/grok.json",
            "reasoning/n.json", "attachments/1-1-0001/a.txt", "subagents/1-1-0001.json", "agents/grok/workspace/f.txt", "config/tools/grok.json",
            "log/pilot.jsonl", "config/pilot.json", "config/orbit-budget.json",
            "config/pilot-handover-addendum.json", "config/pilot-migration-v1",
            "config/sessions/grok.json", "config/context/grok.json", "config/workspace-grok.txt",
            "config/account-usage.json",
        ]
        let kept = [
            "grok/bin/grok", "codex/auth.json", "codex/config.toml", "github/bin/gh", "config/github-repos.json", "config/agent-order.json", "config/unknown.txt",
        ]
        for file in cleared + kept { try writeFile(file, in: root) }

        let removed = try AppReset.run(root: root)
        try expectEqual(Set(removed), Set(AppReset.removedItems), "every listed item existed and was removed")
        for file in cleared {
            try expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path), "gone: \(file)")
        }
        for file in kept {
            try expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path), "kept: \(file)")
        }
    },

    Check(name: "start over: never removes sign-in folders, and a second run is harmless") {
        for item in AppReset.removedItems {
            for keep in ["grok", "codex", "github"] {
                try expect(!item.hasPrefix(keep), "\(item) would remove \(keep)")
            }
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-reset-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try expectEqual(try AppReset.run(root: root), [], "nothing to remove on a fresh folder")
    },

    Check(name: "reset rebuild: only the project copy of the app is rebuilt") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-rebuild-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = root.appendingPathComponent("build/CommsDeck.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try "package".write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let script = root.appendingPathComponent("scripts/make-app.sh")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/bash\nprintf rebuilt > rebuilt-marker\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        try expectEqual(DevAppRebuild.sourceRoot(for: bundle)?.path, root.path, "the repository beside build/")
        let installed = URL(fileURLWithPath: "/Applications/CommsDeck.app", isDirectory: true)
        try expect(DevAppRebuild.sourceRoot(for: installed) == nil, "an installed app is not rebuilt")
        let other = root.appendingPathComponent("build/Other.app", isDirectory: true)
        try expect(DevAppRebuild.sourceRoot(for: other) == nil, "a different app name is not rebuilt")

        try DevAppRebuild.rebuild(sourceRoot: root)
        let marker = try String(contentsOf: root.appendingPathComponent("rebuilt-marker"), encoding: .utf8)
        try expectEqual(marker, "rebuilt", "the build script ran")

        try "#!/bin/bash\necho swift failed\nexit 1\n".write(to: script, atomically: true, encoding: .utf8)
        do {
            try DevAppRebuild.rebuild(sourceRoot: root)
            try expect(false, "a failed script should throw")
        } catch {
            try expect(error.localizedDescription.contains("swift failed"), "the script output is kept: \(error.localizedDescription)")
        }
    },
]

let repositoryContextChecks: [Check] = [

    Check(name: "agent context: the loaded GitHub repositories are described, with the open one marked") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-repo-context-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("projects/demo", isDirectory: true)
        let git = folder.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        try """
        [core]
        \trepositoryformatversion = 0
        [remote "origin"]
        \turl = https://github.com/octo/demo.git
        \tfetch = +refs/heads/*:refs/remotes/origin/*
        """.write(to: git.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/feature/x\n".write(to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("config"), withIntermediateDirectories: true)
        try RepositoryStore(root: root).save(RepositoryList(paths: [folder.path], selected: folder.path))

        let loaded = RepositoryContext.load(root: root)
        try expectEqual(loaded.count, 1, "one repository")
        try expectEqual(loaded[0].gitHubAddress, "github.com/octo/demo", "GitHub address")
        try expectEqual(loaded[0].branch, "feature/x", "branch")
        try expect(loaded[0].isOpen, "marked open")

        let hidden = RepositoryContext.statusLines(loaded, showFolders: false).joined(separator: "\n")
        try expect(hidden.contains("demo, open, github.com/octo/demo, branch feature/x"), "summary line: \(hidden)")
        try expect(!hidden.contains(folder.path), "no folder path for agents without file access")
        let shown = RepositoryContext.statusLines(loaded, showFolders: true).joined(separator: "\n")
        try expect(shown.contains("folder \(folder.path)"), "folder shown when files are readable")

        let briefing = AgentBriefing(seat: "grok", otherAgents: [], policy: .allOff, workspacePath: "/tmp/ws", repositories: loaded)
        try expect(briefing.statusBlock().contains("github.com/octo/demo"), "the status block carries the repositories")
        try expect(AgentBriefing(seat: "grok", otherAgents: [], policy: .allOff, workspacePath: "/tmp/ws").statusBlock().contains("none."), "says none when empty")
    },

    Check(name: "agent context: a repository with no GitHub remote and a detached HEAD are described honestly") {
        try expectEqual(RepositoryContext.originURL(inConfig: "[remote \"upstream\"]\n\turl = x\n"), nil, "no origin")
        try expectEqual(RepositoryContext.branch(inHead: "abc123\n"), "detached", "detached")
        try expectEqual(RepositoryContext.branch(inHead: ""), nil, "empty HEAD")
        let line = RepositoryContext.statusLines([RepositoryContext(name: "local", folder: "/x", gitHubAddress: nil, branch: "main", isOpen: false)], showFolders: false)
        try expect(line.contains { $0.contains("no GitHub remote") }, "no remote said")
    },
]
