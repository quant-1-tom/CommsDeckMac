//
//  VersionChecks.swift
//  CommsDeckSelfTest
//
//  Checks for version changes on push: the numbers, the agent's reply tag, the owner's
//  setting, the bump committed with a real push, and what agents are told.
//

import CommsDeckCore
import Foundation

private func makeFolder(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-version-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let versionChecks: [Check] = [

    Check(name: "version change: a feature raises the middle number, a fix the last") {
        try expectEqual(VersionChange.feature.bumped("0.3.4"), "0.4.0", "feature resets the last")
        try expectEqual(VersionChange.fix.bumped("0.3.4"), "0.3.5", "fix raises the last")
        try expectEqual(VersionChange.feature.bumped("1.9.9"), "1.10.0", "middle can pass nine")
        try expectEqual(VersionChange.fix.bumped(" 0.3.0\n"), "0.3.1", "surrounding space is ignored")
        try expect(VersionChange.fix.bumped("0.3") == nil, "two numbers is refused")
        try expect(VersionChange.feature.bumped("abc") == nil, "not a number is refused")
        try expect(VersionChange.fix.bumped("1.0.0-beta") == nil, "suffixes are refused, so nothing is guessed")
    },

    Check(name: "version change: the agent's tag is read and removed from the reply") {
        let reply = "Done, the panel is in.\n\n[[version-change: feature]]"
        let extracted = VersionChange.extractTag(from: reply)
        try expectEqual(extracted.change, .feature, "tag read")
        try expectEqual(extracted.text, "Done, the panel is in.", "tag removed, text kept")

        let upper = VersionChange.extractTag(from: "Fixed the typo. [[ VERSION-CHANGE :FIX ]]")
        try expectEqual(upper.change, .fix, "case and spacing are forgiven")
        try expect(!upper.text.contains("[["), "tag removed")

        let none = VersionChange.extractTag(from: "No tag here.")
        try expect(none.change == nil && none.text == "No tag here.", "no tag leaves the text alone")

        let bad = VersionChange.extractTag(from: "[[version-change: major]]")
        try expect(bad.change == nil, "only fix or feature are accepted")
    },

    Check(name: "version change: the owner's setting is saved and read back, and defaults to fix") {
        let root = try makeFolder("store")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VersionChangeStore(root: root)
        try expectEqual(store.load(), .fix, "default")
        try store.save(.feature)
        try expectEqual(store.load(), .feature, "saved")
        try "nonsense".write(to: store.fileURL, atomically: true, encoding: .utf8)
        try expectEqual(store.load(), .fix, "a damaged setting falls back to fix")
    },

    Check(name: "version change: pushing raises VERSION in its own commit, and the push sends it") {
        isolateGitForVersionChecks()
        defer { restoreGitForVersionChecks() }
        let base = try makeFolder("push")
        defer { try? FileManager.default.removeItem(at: base) }
        let runner = GitRunner(gh: nil)
        let remote = base.appendingPathComponent("remote.git")
        _ = runner.run(["init", "-q", "--template=", "--bare", "-b", "main", remote.path], in: base)
        let work = base.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: work)
        let repo = try GitRepository.locate(work, runner: runner)
        _ = runner.run(["remote", "add", "origin", remote.path], in: repo.root)

        // No VERSION file: nothing is bumped.
        try "a\n".write(to: repo.root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try repo.stage(["a.txt"])
        try repo.commit(summary: "First", description: "")
        let noBump = try repo.bumpVersion(.feature)
        try expect(noBump == nil, "no VERSION file, no bump")

        try "0.3.0\n".write(to: repo.root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try repo.stage(["VERSION"])
        try repo.commit(summary: "Add version", description: "")
        try "b\n".write(to: repo.root.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try repo.stage(["b.txt"])
        try repo.commit(summary: "Unrelated work", description: "")
        try "c\n".write(to: repo.root.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)

        let bumped = try repo.bumpVersion(.feature)
        try expectEqual(bumped, "0.4.0", "feature bump")
        let versionText = try String(contentsOf: repo.root.appendingPathComponent("VERSION"), encoding: .utf8)
        try expectEqual(versionText.trimmingCharacters(in: .whitespacesAndNewlines), "0.4.0", "file written")
        let subjects = try repo.log().prefix(1).map(\.subject)
        try expectEqual(subjects, ["Version 0.4.0"], "its own commit")
        let changes = try repo.status().changes
        try expect(changes.contains { $0.path == "c.txt" }, "unrelated unsaved work is left alone")

        try repo.push(branch: "main", hasUpstream: false)
        let remoteLog = runner.run(["log", "-1", "--format=%s", "main"], in: remote)
        try expectEqual(remoteLog.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "Version 0.4.0", "the pushed tip is the version commit")
    },

    Check(name: "version change: agents are told the repositories, versions and the next push, and the tag") {
        let root = try makeFolder("context")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("demo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "0.3.2\n".write(to: folder.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try RepositoryStore(root: root).save(RepositoryList(paths: [folder.path], selected: folder.path))
        try VersionChangeStore(root: root).save(.feature)

        let repos = RepositoryContext.load(root: root)
        let briefing = AgentBriefing(
            seat: "codex", otherAgents: [], policy: .allOff, workspacePath: "/tmp/ws",
            repositories: repos, nextVersionChange: VersionChangeStore(root: root).load()
        )
        let text = briefing.statusBlock()
        try expect(text.contains("demo, open"), "repository and open state")
        try expect(text.contains("version 0.3.2"), "its version")
        try expect(text.contains("Next push: the owner has set it to feature"), "the owner's setting")
        try expect(text.contains("[[version-change: feature]]"), "the tag an agent uses")
        try expect(!text.contains(folder.path), "no folder path for an agent that cannot read files")

        let none = AgentBriefing(seat: "codex", otherAgents: [], policy: .allOff, workspacePath: "/tmp/ws").statusBlock()
        try expect(none.contains("none."), "no repositories said so")
    },

    Check(name: "version change: publishRelease skips non-GitHub remotes and attaches built release files for GitHub remotes") {
        isolateGitForVersionChecks()
        defer { restoreGitForVersionChecks() }
        let base = try makeFolder("release")
        defer { try? FileManager.default.removeItem(at: base) }

        // Fake `gh` binary that records its arguments and prints a release URL.
        let ghHome = base.appendingPathComponent("gh-home", isDirectory: true)
        let ghBin = ghHome.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: ghBin, withIntermediateDirectories: true)
        let argsLog = base.appendingPathComponent("gh-args.txt")
        let fakeGH = ghBin.appendingPathComponent("gh")
        let ghScript = """
        #!/bin/bash
        printf '%s\\n' "$@" > "\(argsLog.path)"
        echo "https://github.com/example/demo/releases/tag/$3"
        """
        try ghScript.write(to: fakeGH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeGH.path)

        let runner = GitRunner(gh: GitHubCLI(home: ghHome))
        let work = base.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        _ = runner.run(["init", "-q", "--template=", "-b", "main"], in: work)
        let repo = try GitRepository.locate(work, runner: runner)

        // Non-GitHub remote: no release is created.
        _ = runner.run(["remote", "add", "origin", "/tmp/not-github.git"], in: repo.root)
        let skipped = try repo.publishRelease(version: "0.4.1", branch: "main")
        try expect(skipped == nil, "non-GitHub remote skips release")
        try expect(!FileManager.default.fileExists(atPath: argsLog.path), "gh was not called")

        // GitHub remote without a build script: creates a release without assets.
        _ = runner.run(["remote", "set-url", "origin", "https://github.com/example/demo.git"], in: repo.root)
        let plainURL = try repo.publishRelease(version: "0.4.1", branch: "main")
        try expectEqual(plainURL?.absoluteString, "https://github.com/example/demo/releases/tag/v0.4.1", "release URL returned")
        let plainArgs = try String(contentsOf: argsLog, encoding: .utf8)
        try expect(plainArgs.contains("release\ncreate\nv0.4.1\n--target\nmain\n--title\nv0.4.1\n--generate-notes"), "plain release args")

        // With scripts/build-release.sh: a fix and a feature each bump VERSION, build the disk
        // image for the new number, and publish their own release with the files attached.
        let scriptsDir = repo.root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        let buildScript = scriptsDir.appendingPathComponent("build-release.sh")
        let fakeBuild = """
        #!/bin/bash
        V="$(tr -d '[:space:]' < VERSION)"
        mkdir -p dist
        echo dmg > "dist/CommsDeck-$V.dmg"
        echo sha > "dist/CommsDeck-$V.dmg.sha256"
        """
        try fakeBuild.write(to: buildScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: buildScript.path)
        try "0.4.0\n".write(to: repo.root.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try repo.stage(["VERSION"])
        try repo.commit(summary: "Version 0.4.0", description: "")

        for (kind, expected) in [(VersionChange.fix, "0.4.1"), (VersionChange.feature, "0.5.0")] {
            let bumped = try repo.bumpVersion(kind)
            try expectEqual(bumped, expected, "\(kind) raises VERSION")
            let url = try repo.publishRelease(version: expected, branch: "main")
            try expectEqual(url?.absoluteString, "https://github.com/example/demo/releases/tag/v\(expected)", "\(kind) release URL returned")
            let args = try String(contentsOf: argsLog, encoding: .utf8)
            try expect(args.contains("v\(expected)\n"), "\(kind) publishes tag v\(expected)")
            try expect(args.contains("dist/CommsDeck-\(expected).dmg"), "\(kind) attaches its disk image")
            try expect(args.contains("dist/CommsDeck-\(expected).dmg.sha256"), "\(kind) attaches its checksum")
        }
    },
]

private func isolateGitForVersionChecks() {
    setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1)
    setenv("GIT_CONFIG_NOSYSTEM", "1", 1)
    setenv("GIT_AUTHOR_NAME", "Check Author", 1)
    setenv("GIT_AUTHOR_EMAIL", "author@example.com", 1)
    setenv("GIT_COMMITTER_NAME", "Check Committer", 1)
    setenv("GIT_COMMITTER_EMAIL", "committer@example.com", 1)
}

private func restoreGitForVersionChecks() {
    for key in ["GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM", "GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL"] {
        unsetenv(key)
    }
}
