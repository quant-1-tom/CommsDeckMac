//
//  ShellPolicyChecks.swift
//  CommsDeckSelfTest
//
//  SEC-03: the shared egress allowlist and privileged-command denial. The pure
//  checks cover the evaluators in `AgentSandbox` and the rules each CLI is
//  configured with. The fake-CLI check proves a turn with the shell on still
//  runs an allowed command inside the workspace while the privileged rules and
//  the host-scoped Fetch rules are in the config the CLI receives.
//
//  Rule enforcement itself lives inside the vendor CLIs; no check here runs a
//  real provider. `docs/THREAT_REGISTER.md` (X16, §3.5) records which providers
//  these rules reach and which stay OFF.
//

import CommsDeckCore
import Foundation

/// A fake `devin` in `<root>/devin-home/bin`, picked up through `COMMS_DECK_DEVIN_HOME`,
/// that runs one allowed command in its working folder and copies its config out.
private struct FakeDevinShellTurn {
    let root: URL
    let dispatcher: DevinDispatcher
    let mailbox: Mailbox

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-shell-check-\(UUID())")
        let home = root.appendingPathComponent("devin-home", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        config=
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --config) config="$2"; shift ;;
            esac
            shift
        done
        /bin/cat "$config" > ./received-config.json
        /usr/bin/touch ./allowed-in-workspace.txt
        printf 'Shell work done.\\nPASSED\\n'
        """
        let executable = bin.appendingPathComponent("devin")
        try script.write(to: executable, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        setenv("COMMS_DECK_DEVIN_HOME", home.path, 1)
        let mailbox = Mailbox(root: root)
        self.root = root
        self.mailbox = mailbox
        self.dispatcher = DevinDispatcher(mailbox: mailbox, cli: DevinCLI.appOwned())
    }

    func cleanup() {
        unsetenv("COMMS_DECK_DEVIN_HOME")
        try? FileManager.default.removeItem(at: root)
    }

    /// The allow/deny lists the CLI actually received for the turn.
    func rules() throws -> (allow: [String], deny: [String]) {
        let data = try Data(contentsOf: root.appendingPathComponent("agents/devin/workspace/received-config.json"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let permissions = object?["permissions"] as? [String: Any]
        let allow = permissions?["allow"] as? [String] ?? []
        let deny = permissions?["deny"] as? [String] ?? []
        return (allow, deny)
    }
}

/// The values a repeated flag was given, in order.
private func values(of flag: String, in arguments: [String]) -> [String] {
    var out: [String] = []
    var index = arguments.startIndex
    while index < arguments.endIndex {
        if arguments[index] == flag, arguments.index(after: index) < arguments.endIndex {
            out.append(arguments[arguments.index(after: index)])
            index = arguments.index(after: index)
        }
        index = arguments.index(after: index)
    }
    return out
}

let shellPolicyChecks: [Check] = [

    Check(name: "shell policy: privileged commands are recognised wherever they appear in a line") {
        try expect(AgentSandbox.isPrivilegedCommand("sudo rm -rf /tmp/x"), "sudo is privileged")
        try expect(AgentSandbox.isPrivilegedCommand("/usr/bin/sudo -u root id"), "an absolute sudo path is privileged")
        try expect(AgentSandbox.isPrivilegedCommand("VAR=1 sudo -E id"), "sudo after an environment assignment is privileged")
        try expect(AgentSandbox.isPrivilegedCommand("env sudo id"), "sudo behind env is privileged")
        try expect(AgentSandbox.isPrivilegedCommand("echo hi; launchctl load x.plist"), "a chained launchctl is privileged")
        try expect(AgentSandbox.isPrivilegedCommand("git status && security unlock-keychain k"), "a chained security is privileged")
        try expect(AgentSandbox.isPrivilegedCommand("pmset -a sleep 0"), "pmset is privileged")
        try expect(!AgentSandbox.isPrivilegedCommand("git status"), "a normal command is not privileged")
        try expect(!AgentSandbox.isPrivilegedCommand("sudont --version"), "a word that only starts like a privileged name is not")
        try expect(!AgentSandbox.isPrivilegedCommand("echo sum=1"), "an argument that looks like an assignment is not a command")
    },

    Check(name: "shell policy: egress host extraction denies unauthorized hosts") {
        try expect(AgentSandbox.blockedEgressHosts(in: "git push origin main").isEmpty,
                   "a command without a web address has no blocked hosts")
        try expectEqual(AgentSandbox.blockedEgressHosts(in: "curl -sS https://example.com/page"), ["example.com"],
                        "an unknown host is blocked")
        try expect(AgentSandbox.blockedEgressHosts(in: "curl -sS https://api.github.com/repos").isEmpty,
                   "an allowlisted host is allowed")
        try expectEqual(AgentSandbox.blockedEgressHosts(in: "curl https://EVIL.example/a https://api.github.com/b https://evil.example/c"),
                        ["evil.example"], "allowlisted hosts pass and unknown ones are named once, in order")
        try expect(AgentSandbox.blockedEgressHosts(in: "curl https://raw.githubusercontent.com/owner/repo/main/x").isEmpty,
                   "a raw GitHub host on the list is allowed")
    },

    Check(name: "shell policy: Devin config denies privileged commands and scopes Fetch to the allowlist") {
        let on = DevinCLI.permissions(for: AgentToolPolicy(enabled: [.readFiles, .editFiles, .runCommands, .useWeb]))
        try expect(on.deny.contains("exec(sudo:*)"), "the privileged exec deny rules are present")
        try expect(!on.deny.contains("exec(/usr/bin/sudo:*)"), "only bare command names get rules")
        try expect(!on.deny.contains("exec"), "the shell itself stays allowed")
        try expectEqual(on.allow.filter { $0.hasPrefix("Fetch(") }.count, AgentSandbox.egressAllowlist.count,
                        "one Fetch rule per allowlisted host")
        try expect(!on.allow.contains("Fetch(*)"), "Fetch(*) is never allowed")
        try expect(on.allow.contains("Fetch(https://api.github.com/*)"), "the GitHub API host is allowed")

        let off = DevinCLI.permissions(for: .allOff)
        try expect(off.deny.contains("exec") && off.deny.contains("Fetch(*)"), "with everything off the tools stay denied")
        try expect(off.deny.filter { $0.contains("sudo") }.isEmpty, "no privileged rules are added when the shell is off")

        let webOnly = DevinCLI.permissions(for: AgentToolPolicy(enabled: [.runCommands]))
        try expectEqual(webOnly.allow, ["exec"], "the shell stays allowed with web off")
        try expect(webOnly.deny.contains("Fetch(*)") && webOnly.deny.contains("exec(sudo:*)"),
                   "web off keeps Fetch denied and privileged commands denied with the shell on")
    },

    Check(name: "shell policy: Grok args deny privileged commands even with the shell on") {
        let arguments = AgentToolPolicy(enabled: [.runCommands, .useWeb]).cliArguments()
        try expect(values(of: "--allow", in: arguments).contains("Bash"), "the shell stays allowed")
        for rule in ["sudo", "su", "launchctl", "security"] {
            try expect(values(of: "--deny", in: arguments).contains("Bash(\(rule):*)"),
                       "Bash(\(rule):*) is denied")
        }
        let off = AgentToolPolicy.allOff.cliArguments()
        try expectEqual(values(of: "--deny", in: off), ["*"], "all off stays one blanket deny")
    },

    Check(name: "shell policy: an allowed command works in the workspace beside the deny rules") {
        let fake = try FakeDevinShellTurn()
        defer { fake.cleanup() }
        // Saved policies are normalized, so a partly-on group would load as all off;
        // a real configured seat switches a whole group on.
        var policy = AgentToolPolicy.allOff
        policy.set(.administrator, to: true)
        try AgentToolStore(root: fake.root).save(policy, seat: "devin")
        _ = try fake.mailbox.send(from: "owner", to: "devin", text: "touch a file in your workspace")
        try expectEqual(fake.dispatcher.processInbox(), .replied(recipient: "owner"), "the turn ran")
        let reply = fake.mailbox.pending(for: "owner").first?.text ?? ""
        try expect(reply.contains("PASSED"), "the allowed command finished")
        let workspace = fake.root.appendingPathComponent("agents/devin/workspace", isDirectory: true)
        try expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("allowed-in-workspace.txt").path),
                   "the allowed command wrote inside the workspace")
        let rules = try fake.rules()
        try expect(DevinCLI.configDenial(allow: rules.allow, deny: rules.deny) == nil,
                   "the rule set the CLI received passes the launch gate")
        try expect(rules.allow.contains("exec"), "the shell was allowed for the turn")
        try expect(rules.deny.contains("exec(sudo:*)"),
                   "the privileged deny rules were in the config the CLI received")
        try expect(!rules.deny.contains("exec"), "plain commands are not denied")
        try expect(!rules.deny.contains("exec(touch:*)"), "an allowed command name is not denied")
        try expect(!rules.allow.contains("Fetch(*)"), "every host is never allowed; only allowlisted ones are")
    },

    Check(name: "shell policy: the launch gate refuses a privileged command and a non-allowlisted host before the process starts") {
        // A rule set that allows every host is refused.
        try expect(DevinCLI.configDenial(allow: ["exec", "Fetch(*)"], deny: AgentSandbox.privilegedDenyRules(tool: "exec")) != nil,
                   "Fetch(*) is refused by the launch gate")
        // A rule set that names a host outside the allowlist is refused, naming the host.
        let denial = DevinCLI.configDenial(allow: ["exec", "Fetch(https://example.com/*)"],
                                           deny: AgentSandbox.privilegedDenyRules(tool: "exec"))
        try expect(denial?.contains("example.com") == true, "a non-allowlisted Fetch host is refused: \(denial ?? "nothing")")
        // A rule set that grants a privileged command is refused.
        try expect(DevinCLI.configDenial(allow: ["exec(sudo:*)"], deny: []) != nil,
                   "an allow rule for a privileged command is refused")
        // With the shell allowed, a missing privileged deny is refused.
        try expect(DevinCLI.configDenial(allow: ["exec"], deny: []) != nil,
                   "the shell allowed without the privileged denies is refused")
        // The configuration the app actually generates for a full policy passes the gate.
        let on = DevinCLI.permissions(for: AgentToolPolicy(enabled: [.readFiles, .editFiles, .runCommands, .useWeb]))
        try expect(DevinCLI.configDenial(allow: on.allow, deny: on.deny) == nil,
                   "the generated rule set passes the launch gate")
        // The shell-command gate refuses before any process starts, with no model call.
        try expect(AgentSandbox.shellDenial(for: "sudo id")?.contains("privileged") == true,
                   "a privileged command is refused")
        try expect(AgentSandbox.shellDenial(for: "git push && curl -sS https://example.com/x")?.contains("example.com") == true,
                   "a chained non-allowlisted host is refused")
        try expect(AgentSandbox.shellDenial(for: "curl -sS https://api.github.com/rate_limit") == nil,
                   "an allowlisted host command may start")
        try expect(AgentSandbox.shellDenial(for: "git status") == nil, "a plain command may start")
    },
]
