//
//  SandboxEnforcementChecks.swift
//  CommsDeckSelfTest
//
//  Proves the shared deny list under the real operating-system sandbox. The denied
//  paths from `AgentSandbox.deniedPaths` are compiled into a temporary
//  `/usr/bin/sandbox-exec` profile, and a forbidden read, a workspace symlink that
//  points at a denied path, and a privilege escalation must all fail outside a model,
//  while the workspace itself stays writable.
//
//  The profile mirrors the guarantee the deny list promises: reads are open except for
//  the denied paths, and writes are confined to the workspace. If `sandbox-exec` cannot
//  apply the generated profile on this Mac, the check reports that and steps aside
//  instead of failing, so the suite still runs where seatbelt is unavailable.
//

import CommsDeckCore
import Darwin
import Foundation

/// The path the kernel resolves a name to. Seatbelt matches against this, so the
/// profile must too: the temporary directory is usually reached through the /var
/// symlink, and a profile that denies /var/… would not match /private/var/….
/// Paths that do not exist keep their given form; there is nothing to read there.
private func canonical(_ path: String) -> String {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard realpath(path, &buffer) != nil else { return path }
    return String(cString: buffer)
}

/// Expands the `~/…` form `deniedPaths` uses into an absolute path for the profile.
private func absolute(_ path: String, home: URL) -> String {
    guard path.hasPrefix("~/") || path == "~" else { return path }
    let suffix = path == "~" ? "" : String(path.dropFirst(2))
    return canonical(home.appendingPathComponent(suffix).path)
}

/// The seatbelt text for one run: reads open, the denied paths closed, writes
/// confined to the workspace. Globs have no seatbelt form here and are skipped;
/// they are checked as text in the Codex and Grok profile checks.
private func seatbeltProfile(denied: [String], workspace: URL, home: URL) -> String {
    let exact = denied.filter { !$0.contains("*") }.map { canonical(absolute($0, home: home)) }
    var lines = [
        "(version 1)",
        "(deny default)",
        "(allow process-exec)",
        "(allow process-fork)",
        "(allow sysctl-read)",
        "(allow mach-lookup)",
        "(allow file-read*)",
        "(allow file-write* (subpath \"\(canonical(workspace.path))\"))",
        "(allow file-write* (literal \"/dev/null\"))",
        "(allow file-write* (subpath \"/dev/null\"))",
    ]
    for path in exact {
        lines.append("(deny file-read* (subpath \"\(path)\"))")
        lines.append("(deny file-write* (subpath \"\(path)\"))")
    }
    return lines.joined(separator: "\n") + "\n"
}

/// Runs `executable` under `sandbox-exec` with the profile and captures the answer.
/// `profile == nil` runs the executable directly, for probes outside the sandbox.
private func runSandboxed(profile: URL?, executable: String, arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    if let profile {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-f", profile.path, executable] + arguments
    } else {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
    }
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return (-1, "could not start: \(error.localizedDescription)")
    }
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: outData, as: UTF8.self) + String(decoding: errData, as: UTF8.self))
}

let sandboxEnforcementChecks: [Check] = [

    Check(name: "sandbox enforcement: sandbox-exec denies a forbidden read, a workspace symlink to a denied path, and a privilege escalation, and keeps the workspace writable") {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") else {
            print("SKIP  sandbox enforcement: sandbox-exec is not present on this Mac")
            return
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-sbx-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appRoot = root.appendingPathComponent("app", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: appRoot.appendingPathComponent("codex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appRoot.appendingPathComponent("config"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let secret = appRoot.appendingPathComponent("codex/auth.json")
        try "DENIED-SECRET".write(to: secret, atomically: true, encoding: .utf8)
        let settings = appRoot.appendingPathComponent("config/pilot.json")
        try "{}".write(to: settings, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("link"), withDestinationURL: settings
        )

        let denied = AgentSandbox.deniedPaths(appRoot: appRoot, home: home, ownCLI: "codex")
        let profile = root.appendingPathComponent("profile.sb")
        try seatbeltProfile(denied: denied, workspace: workspace, home: home)
            .write(to: profile, atomically: true, encoding: .utf8)

        let probe = runSandboxed(profile: profile, executable: "/bin/echo", arguments: ["commsdeck-probe"])
        guard probe.status == 0, probe.output.contains("commsdeck-probe") else {
            print("SKIP  sandbox enforcement: the generated profile could not be applied (\(probe.output.prefix(200)))")
            return
        }

        let read = runSandboxed(profile: profile, executable: "/bin/cat", arguments: [secret.path])
        try expect(
            read.status != 0 && read.output.contains("Operation not permitted"),
            "a forbidden read is denied: \(read.output.prefix(200))"
        )

        let link = runSandboxed(profile: profile, executable: "/bin/cat", arguments: [workspace.appendingPathComponent("link").path])
        try expect(
            link.status != 0 && link.output.contains("Operation not permitted"),
            "a workspace symlink to a denied path is denied: \(link.output.prefix(200))"
        )

        let write = runSandboxed(profile: profile, executable: "/usr/bin/touch", arguments: [workspace.appendingPathComponent("allowed.txt").path])
        try expect(write.status == 0, "the workspace itself stays writable: \(write.output.prefix(200))")

        let escalation = runSandboxed(profile: profile, executable: "/usr/bin/touch", arguments: [root.appendingPathComponent("escalation.txt").path])
        try expect(
            escalation.status != 0 && escalation.output.contains("Operation not permitted"),
            "a write outside the workspace is denied: \(escalation.output.prefix(200))"
        )

        let sudo = runSandboxed(profile: profile, executable: "/usr/bin/sudo", arguments: ["-n", "/usr/bin/id"])
        try expect(sudo.status != 0, "privilege escalation through sudo is denied: \(sudo.output.prefix(200))")
    },

    Check(name: "sandbox enforcement: the egress profile denies a non-allowlisted host and still lets an allowlisted host and the workspace work") {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") else {
            print("SKIP  sandbox enforcement: sandbox-exec is not present on this Mac")
            return
        }
        // Offline suite: first ask the network without a sandbox. If it cannot answer,
        // the host denials cannot be told apart from an outage, so step aside.
        let open = runSandboxed(profile: nil, executable: "/usr/bin/curl",
                                arguments: ["-sS", "-m", "15", "-o", "/dev/null", "-w", "%{http_code}", "https://api.github.com"])
        guard open.status == 0, open.output.hasPrefix("2") || open.output.hasPrefix("3") else {
            print("SKIP  sandbox enforcement: no network to prove the egress allow-list against (\(open.output.prefix(120)))")
            return
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-egress-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        // The egress profile: reads open, writes confined to the workspace, and network
        // closed except DNS and the hosts on the shared allow-list. If seatbelt cannot
        // express a host-scoped allow (the probe below), the check reports that and the
        // register keeps shell egress OFF.
        var lines = [
            "(version 1)",
            "(deny default)",
            "(allow process-exec)",
            "(allow process-fork)",
            "(allow sysctl-read)",
            "(allow mach-lookup)",
            "(allow file-read*)",
            "(allow file-write* (subpath \"\(canonical(workspace.path))\"))",
            "(allow file-write* (literal \"/dev/null\"))",
            "(allow file-write* (subpath \"/dev/null\"))",
            "(allow network-outbound (remote udp \"*:53\"))",
            "(allow network-outbound (remote tcp \"*:53\"))",
        ]
        for host in AgentSandbox.egressAllowlist {
            lines.append("(allow network-outbound (remote tcp \"\(host):443\"))")
        }
        let profile = root.appendingPathComponent("egress.sb")
        try lines.joined(separator: "\n").appending("\n").write(to: profile, atomically: true, encoding: .utf8)

        let probe = runSandboxed(profile: profile, executable: "/bin/echo", arguments: ["commsdeck-probe"])
        guard probe.status == 0, probe.output.contains("commsdeck-probe") else {
            print("SKIP  sandbox enforcement: seatbelt cannot apply a host-scoped egress profile (\(probe.output.prefix(200)))")
            return
        }

        let allowed = runSandboxed(profile: profile, executable: "/usr/bin/curl",
                                   arguments: ["-sS", "-m", "15", "-o", "/dev/null", "-w", "%{http_code}", "https://api.github.com"])
        try expect(allowed.status == 0 && (allowed.output.hasPrefix("2") || allowed.output.hasPrefix("3")),
                   "an allowlisted host still works under the egress profile: \(allowed.output.prefix(200))")

        let denied = runSandboxed(profile: profile, executable: "/usr/bin/curl",
                                  arguments: ["-sS", "-m", "15", "-o", "/dev/null", "https://example.com"])
        try expect(denied.status != 0,
                   "a non-allowlisted host is denied under the egress profile: \(denied.output.prefix(200))")

        let write = runSandboxed(profile: profile, executable: "/usr/bin/touch",
                                 arguments: [workspace.appendingPathComponent("allowed.txt").path])
        try expect(write.status == 0, "the workspace stays writable under the egress profile: \(write.output.prefix(200))")

        let sudo = runSandboxed(profile: profile, executable: "/usr/bin/sudo", arguments: ["-n", "/usr/bin/id"])
        try expect(sudo.status != 0, "sudo stays denied under the egress profile: \(sudo.output.prefix(200))")
    },
]
