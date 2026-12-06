//
//  ApprovalInspectorChecks.swift
//  CommsDeckSelfTest
//
//  UX-03: the exact-action approval inspector. Nothing is approved by default, Deny closes
//  without running, and a changed diff fingerprint or destination drops the pending
//  approval so the old action never runs. The state is driven through
//  `OwnerApprovalInspection` (CommsDeckCore); the view and model wiring are read as source.
//

import CommsDeckCore
import Foundation

private func inspectorSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    do {
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.components(separatedBy: "\n").map { line -> String in
            guard let range = line.range(of: "//") else { return line }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    } catch {
        throw CheckFailure(message: "cannot read \(path) from the package root")
    }
}

private func inspectorRegion(_ source: String, from start: String, to end: String) throws -> Substring {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex) else {
        throw CheckFailure(message: "source region \(start) … \(end) not found")
    }
    return source[a.lowerBound..<b.lowerBound]
}

private let inspectorRoot = URL(fileURLWithPath: "/tmp/ux03-repo", isDirectory: true)
private let inspectorNow = Date(timeIntervalSince1970: 1_800_000_000)

private func pushIntent(head: String = "aaa111", remoteURL: String = "git@github.com:o/n.git") -> OwnerGitIntent {
    .push(root: inspectorRoot, branch: "main", headOID: head, upstream: "origin/main",
          remoteURL: remoteURL, version: "1.2.3", kind: .fix)
}

/// Approves through the inspection and "runs" only if an approval was made.
private func approveAndRun(_ inspection: inout OwnerApprovalInspection, live: OwnerGitIntent?,
                           at now: Date = inspectorNow, runs: inout Int) {
    if inspection.approve(live: live, now: now) != nil { runs += 1 }
}

let approvalInspectorChecks: [Check] = [

    Check(name: "UX-03: no approval exists by default and Deny is the default control") {
        let inspection = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        try expectEqual(OwnerApprovalInspection.defaultChoice, .deny, "the default choice is Deny")
        try expect(inspection.isOpen, "a new inspection is open")
        try expect(inspection.approval == nil, "no approval exists before the owner approves")

        // The five fields are shown before any approval, in reading order.
        let fields = inspection.fields(now: inspectorNow)
        try expectEqual(fields.map(\.label), ["Diff", "Destination", "Scope", "Risk", "Expiry"], "five fields, Diff first")
        try expectEqual(fields[0].value, pushIntent().diff, "Diff shown is the intent's readable diff")
        try expect(fields[0].value != pushIntent().diffFingerprint, "Diff is not the hex fingerprint")
        for field in fields {
            try expect(!field.value.contains(pushIntent().diffFingerprint), "no field shows the SHA-256 (\(field.label))")
        }
        for fact in ["main", "aaa111", "origin/main", "1.2.3", "1.2.4"] {
            try expect(fields[0].value.contains(fact), "push Diff names \(fact): \(fields[0].value)")
        }
        try expectEqual(fields[1].value, pushIntent().destination, "destination shown is the intent's")
        try expectEqual(fields[2].value, PolicyScope.gitPush.rawValue, "scope is the action's policy scope")
        try expectEqual(fields[3].value, "High", "a push is high risk")
        try expect(fields[4].value.hasPrefix("In 5 min"), "expiry is shown: \(fields[4].value)")
        let spoken = inspection.accessibilityLabel(now: inspectorNow)
        for field in fields { try expect(spoken.contains("\(field.label): \(field.value)"), "VoiceOver text carries \(field.label)") }

        // The view: Deny holds Return and starting focus; Approve has no shortcut at all.
        let view = try inspectorSource("Sources/CommsDeck/ApprovalInspectorView.swift")
        let approve = try inspectorRegion(view, from: "Button(\"Approve\"", to: "Button(\"Deny\"")
        let deny = try inspectorRegion(view, from: "Button(\"Deny\"", to: ".padding(20)")
        try expect(!approve.contains("keyboardShortcut"), "Approve must not carry a keyboard shortcut (it would be preselected)")
        try expect(deny.contains(".keyboardShortcut(.defaultAction)"), "Deny is the default (Return) control")
        try expect(view.components(separatedBy: "keyboardShortcut(").count == 2, "only Deny has a keyboard shortcut")
        try expect(view.contains("focused = .deny") && !view.contains("focused = .approve"), "focus starts on Deny, never Approve")
        try expect(view.contains(".onExitCommand { model.denyPendingAction() }"), "Escape denies")
        try expect(view.contains("inspection.fields(now:") && view.contains(".accessibilityLabel(label)")
                   && view.contains(".accessibilityValue(value)"), "VoiceOver reads each field as label and value")
        try expect(approve.contains(".accessibilityLabel(\"Approve\")") && deny.contains(".accessibilityLabel(\"Deny\")"),
                   "VoiceOver names both actions")
        try expect(view.contains("OutboundDisclosureView(disclosure: disclosure)"), "SEC-12 disclosure stays visible in the inspector")
        try expect(spoken.contains("Diff: Push branch main") && !spoken.contains(pushIntent().diffFingerprint),
                   "VoiceOver reads the Diff prose, never the hash")
    },

    Check(name: "UX-03: every owner Git action has a readable Diff built from its fingerprinted facts") {
        let isHex: (String) -> Bool = { $0.count == 64 && $0.allSatisfy { $0.isHexDigit } }

        let fetch = OwnerGitIntent.fetch(root: inspectorRoot, remotes: ["origin", "upstream"], remoteURL: "git@github.com:o/n.git")
        try expect(fetch.diff.contains("No patch") && fetch.diff.contains("origin") && fetch.diff.contains("upstream"),
                   "fetch says there is no patch and names the remotes: \(fetch.diff)")

        let safe = OwnerGitIntent.deleteBranch(root: inspectorRoot, name: "topic", tip: "abc1234", force: false)
        let forced = OwnerGitIntent.deleteBranch(root: inspectorRoot, name: "topic", tip: "abc1234", force: true)
        try expect(safe.diff.contains("topic") && safe.diff.contains("abc1234") && safe.diff.contains("Safe"),
                   "safe delete names branch, tip and safe: \(safe.diff)")
        try expect(forced.diff.contains("Forced"), "forced delete says forced: \(forced.diff)")
        try expect(safe.diffFingerprint != forced.diffFingerprint, "force is still bound by the fingerprint")

        let noVersion = OwnerGitIntent.push(root: inspectorRoot, branch: "dev", headOID: "fff000", upstream: nil,
                                            remoteURL: nil, version: nil, kind: .feature)
        try expect(noVersion.diff.contains("dev") && noVersion.diff.contains("fff000") && noVersion.diff.contains("No VERSION"),
                   "push without VERSION still names branch and commit: \(noVersion.diff)")
        let feature = OwnerGitIntent.push(root: inspectorRoot, branch: "main", headOID: "aaa111", upstream: "origin/main",
                                          remoteURL: nil, version: "1.2.3", kind: .feature)
        try expect(feature.diff.contains("1.2.3 becomes 1.3.0"), "feature push names the version change: \(feature.diff)")

        for intent in [pushIntent(), fetch, safe, forced, noVersion, feature] {
            try expect(!intent.diff.isEmpty && !isHex(intent.diff) && !intent.diff.contains(intent.diffFingerprint),
                       "\(intent.action.rawValue) Diff is prose, not the hash")
            try expect(isHex(intent.diffFingerprint), "\(intent.action.rawValue) still carries a SHA-256 for binding")
        }

        let json = #"{"number":7,"title":"Gate merges","body":"","headRefName":"feature","baseRefName":"main","author":{"login":"octocat"},"url":"https://github.com/o/n/pull/7","isDraft":false,"updatedAt":"2026-12-01T00:00:00Z","headRefOid":"abcd1234","statusCheckRollup":[]}"#
        guard let review = PullRequestReview.parseList("[\(json)]")?.first else { throw CheckFailure(message: "PR fixture did not parse") }
        let merge = OwnerGitIntent.mergePullRequest(review, in: GitHubRemote(owner: "o", name: "n"))
        for fact in ["#7", "abcd1234", "feature", "main"] {
            try expect(merge.diff.contains(fact), "merge Diff names \(fact): \(merge.diff)")
        }
        try expect(!isHex(merge.diff) && !merge.diff.contains(merge.diffFingerprint), "merge Diff is prose, not the hash")
    },

    Check(name: "UX-03: Deny closes without approving or running") {
        var inspection = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        var runs = 0
        inspection.deny()
        try expectEqual(inspection.state, .denied, "Deny closes the inspection")
        approveAndRun(&inspection, live: pushIntent(), runs: &runs)
        try expectEqual(runs, 0, "nothing runs after Deny, even with an unchanged action")
        try expect(inspection.approval == nil, "Deny leaves no approval")

        // The model: Deny drops the pending action and calls no runner.
        let model = try inspectorSource("Sources/CommsDeck/GitHubModel.swift")
        let denyBody = try inspectorRegion(model, from: "func denyPendingAction()", to: "func approvePendingAction()")
        try expect(denyBody.contains("pendingApproval = nil"), "Deny dismisses the inspector")
        for forbidden in ["runPush", "runFetch", "runDeleteBranch", "performPullRequestAction", "perform(",
                          ".approve(", "ownerGrantIDs"] {
            try expect(!denyBody.contains(forbidden), "Deny must not run or approve anything (\(forbidden))")
        }
        let sheet = try inspectorRegion(try inspectorSource("Sources/CommsDeck/ApprovalInspectorView.swift"),
                                        from: "func ownerApprovalInspector", to: "ApprovalInspectorView(model:")
        try expect(sheet.contains("if $0 == nil { model.denyPendingAction() }"), "closing the sheet any other way denies")
    },

    Check(name: "UX-03: a changed fingerprint, destination or action drops the approval and does not run") {
        // Fingerprint changes while open (a new commit): dropped on observe, and Approve does nothing.
        var moved = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        var runs = 0
        try expect(!moved.observe(live: pushIntent(head: "bbb222"), now: inspectorNow), "a new HEAD drops the inspection")
        if case .invalidated(let reason) = moved.state {
            try expect(reason.contains("fingerprint"), "the reason names the fingerprint")
        } else { throw CheckFailure(message: "a changed fingerprint must invalidate") }
        approveAndRun(&moved, live: pushIntent(), runs: &runs)
        try expectEqual(runs, 0, "an invalidated inspection never runs, even if the action changes back")

        // Fingerprint changes between open and the Approve click: approve itself refuses.
        var late = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        approveAndRun(&late, live: pushIntent(head: "ccc333"), runs: &runs)
        try expectEqual(runs, 0, "Approve with a changed fingerprint does not run")
        try expect(late.approval == nil, "no approval for a changed fingerprint")

        // Destination changes (the remote URL): same fingerprint facts, new destination.
        var retargeted = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        let elsewhere = pushIntent(remoteURL: "git@github.com:attacker/n.git")
        try expectEqual(elsewhere.diffFingerprint, pushIntent().diffFingerprint, "fixture: only the destination differs")
        approveAndRun(&retargeted, live: elsewhere, runs: &runs)
        try expectEqual(runs, 0, "Approve with a changed destination does not run")
        if case .invalidated(let reason) = retargeted.state {
            try expect(reason.contains("destination"), "the reason names the destination")
        } else { throw CheckFailure(message: "a changed destination must invalidate") }

        // A different action (fetch instead of the shown push) never runs.
        var swapped = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        approveAndRun(&swapped, live: .fetch(root: inspectorRoot, remotes: ["origin"], remoteURL: nil), runs: &runs)
        try expectEqual(runs, 0, "Approve with a changed action does not run")
        if case .invalidated = swapped.state {} else { throw CheckFailure(message: "a changed action must invalidate") }

        // A vanished action and an expired inspection never run either.
        var gone = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        approveAndRun(&gone, live: nil, runs: &runs)
        var stale = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow, lifetime: 60)
        approveAndRun(&stale, live: pushIntent(), at: inspectorNow.addingTimeInterval(61), runs: &runs)
        try expectEqual(runs, 0, "a missing or expired action does not run")

        // Unchanged: exactly one approval for exactly the shown intent, ending with the inspection.
        var same = OwnerApprovalInspection(intent: pushIntent(), summary: "Push main", now: inspectorNow)
        approveAndRun(&same, live: pushIntent(), at: inspectorNow.addingTimeInterval(10), runs: &runs)
        try expectEqual(runs, 1, "an unchanged action runs once after Approve")
        let approval = try same.approval ?? { throw CheckFailure(message: "approval missing") }()
        try expect(approval.human && approval.actor == OwnerGitIntent.actor, "a human owner approval")
        try expectEqual(approval.diffFingerprint, pushIntent().diffFingerprint, "approval binds the shown fingerprint")
        try expectEqual(approval.destination, pushIntent().destination, "approval binds the shown destination")
        try expectEqual(approval.expiresAt, same.expiresAt, "approval ends when the shown expiry says")
        approveAndRun(&same, live: pushIntent(), runs: &runs)
        try expectEqual(runs, 1, "a second Approve does not run again")

        // The model checks the live intent on Approve and on every reload, and only Approve mints approvals.
        let model = try inspectorSource("Sources/CommsDeck/GitHubModel.swift")
        let approveBody = try inspectorRegion(model, from: "func approvePendingAction()", to: "func revalidatePendingApproval()")
        try expect(approveBody.contains("pending.inspection.approve(live: liveIntent(for: pending.action))"),
                   "Approve re-reads the live intent before approving")
        try expect(model.components(separatedBy: "humanApproval(").count == 1, "the model never mints an approval outside the inspection")
        try expect(model.components(separatedBy: "revalidatePendingApproval()").count >= 5,
                   "status, branches, pull requests and release kind reloads revalidate the open inspector")
        for runner in ["runPush(approval:", "runFetch(approval:", "runDeleteBranch(name, force: force, approval:",
                       "performPullRequestAction(.merge, on: review, approval:"] {
            let calls = model.components(separatedBy: "\n").filter { $0.contains(runner) && !$0.contains("func ") }
            let fromApprove = approveBody.components(separatedBy: "\n").filter { $0.contains(runner) }
            try expect(!fromApprove.isEmpty, "\(runner) runs from Approve")
            try expectEqual(calls.count, fromApprove.count, "\(runner) is called only from Approve")
        }
    },
]
