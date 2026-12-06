//
//  OwnerApprovalInspection.swift
//  CommsDeckCore
//
//  UX-03: the state behind the exact-action approval inspector on the GitHub screen.
//
//  The owner sees one exact `OwnerGitIntent` (readable diff, destination, scope, risk,
//  expiry) before any `ActionApproval` exists. The SHA-256 diff fingerprint is not shown;
//  it only binds the approval to the live action. Deny is the default choice. An approval is
//  minted only by `approve(live:now:)`, only while the inspection is open, only before it
//  expires and only when the live intent still equals the one shown. If the live intent's
//  fingerprint or destination changes while the inspector is open, `observe(live:)` closes
//  the inspection as invalidated, so the old action can never be approved or run.
//
//  The UI lives in `Sources/CommsDeck/ApprovalInspectorView.swift`; this type has no UI so
//  the self-checks can drive it.
//

import Foundation

public struct OwnerApprovalInspection: Equatable, Sendable {

    /// How much damage the action can do. Shown before the owner chooses.
    public enum Risk: String, Equatable, Sendable {
        case low = "Low"
        case medium = "Medium"
        case high = "High"
    }

    /// The two controls the inspector offers. Deny is always the default.
    public enum Choice: String, Equatable, Sendable, CaseIterable {
        case deny = "Deny"
        case approve = "Approve"
    }

    public enum State: Equatable, Sendable {
        /// Shown, nothing approved yet.
        case open
        /// The owner denied or cancelled. Nothing runs.
        case denied
        /// The live action changed (or the inspection expired) while it was open. Nothing runs.
        case invalidated(String)
        /// The owner approved exactly the shown intent.
        case approved(ActionApproval)
    }

    /// The control that keyboard Return and VoiceOver's default action land on.
    public static let defaultChoice: Choice = .deny
    /// The default time the owner has to decide; the approval made ends at the same moment.
    public static let defaultLifetime: TimeInterval = 300

    /// The exact action shown.
    public let intent: OwnerGitIntent
    /// One-line description of the action ("Push main to origin").
    public let summary: String
    public let risk: Risk
    /// The moment the inspection (and any approval made from it) stops being valid.
    public let expiresAt: Date
    public private(set) var state: State = .open

    public init(intent: OwnerGitIntent, summary: String, risk: Risk? = nil,
                now: Date = Date(), lifetime: TimeInterval = OwnerApprovalInspection.defaultLifetime) {
        self.intent = intent
        self.summary = summary
        self.risk = risk ?? Self.risk(of: intent.action)
        self.expiresAt = now.addingTimeInterval(lifetime)
    }

    /// The policy scope the approval would use, as the broker names it.
    public var scope: String { intent.action.requiredScope.rawValue }
    public var diffFingerprint: String { intent.diffFingerprint }
    /// The change in plain words, as shown and spoken (not the fingerprint).
    public var diff: String { intent.diff }
    public var destination: String { intent.destination }

    /// True while the owner can still choose. No approval exists in this state.
    public var isOpen: Bool { state == .open }

    /// The approval, if (and only if) the owner approved the shown intent.
    public var approval: ActionApproval? {
        if case .approved(let approval) = state { return approval }
        return nil
    }

    /// The default risk for an owner Git action.
    public static func risk(of action: PolicyAction) -> Risk {
        switch action {
        case .fetchURL: return .low
        case .gitPush, .mergePullRequest, .gitMerge: return .high
        case .gitDeleteBranch: return .medium
        default: return .high
        }
    }

    /// The five fields, in reading order, as VoiceOver reads them.
    public func fields(now: Date = Date()) -> [(label: String, value: String)] {
        [("Diff", diff),
         ("Destination", destination),
         ("Scope", scope),
         ("Risk", risk.rawValue),
         ("Expiry", expiryText(now: now))]
    }

    /// Plain spoken text for one field: "Destination: /repo -> origin main".
    public func accessibilityLabel(now: Date = Date()) -> String {
        ([summary] + fields(now: now).map { "\($0.label): \($0.value)" }).joined(separator: ". ")
    }

    public func expiryText(now: Date = Date()) -> String {
        let seconds = Int(expiresAt.timeIntervalSince(now).rounded(.down))
        guard seconds > 0 else { return "Expired" }
        let clock = expiresAt.formatted(date: .omitted, time: .standard)
        return seconds >= 60 ? "In \(seconds / 60) min \(seconds % 60) s, at \(clock)" : "In \(seconds) s, at \(clock)"
    }

    /// Deny or Cancel: closes the inspection. Nothing was approved and nothing runs.
    public mutating func deny() {
        guard isOpen else { return }
        state = .denied
    }

    /// Compares the action as it stands now with the one shown. A changed fingerprint,
    /// destination or action drops the pending inspection. Returns true while it is still open.
    @discardableResult
    public mutating func observe(live: OwnerGitIntent?, now: Date = Date()) -> Bool {
        guard isOpen else { return false }
        guard let live else {
            state = .invalidated("The action is no longer available.")
            return false
        }
        if live.diffFingerprint != intent.diffFingerprint {
            state = .invalidated("The change was modified after it was shown (diff fingerprint changed).")
        } else if live.destination != intent.destination {
            state = .invalidated("The destination changed after it was shown.")
        } else if live.action != intent.action {
            state = .invalidated("The action changed after it was shown.")
        } else if now >= expiresAt {
            state = .invalidated("The inspection expired.")
        }
        return isOpen
    }

    /// Approve: mints the human approval for exactly the shown intent, ending when the
    /// inspection ends, but only if `live` still matches. Otherwise the inspection is
    /// invalidated and nil is returned, so the old action is never run.
    public mutating func approve(live: OwnerGitIntent?, now: Date = Date(),
                                 grantID: String = "owner-" + UUID().uuidString.lowercased()) -> ActionApproval? {
        guard observe(live: live, now: now) else { return nil }
        let approval = intent.humanApproval(grantID: grantID, now: now, lifetime: expiresAt.timeIntervalSince(now))
        state = .approved(approval)
        return approval
    }
}
