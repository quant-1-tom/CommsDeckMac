//
//  ApprovalInspectorView.swift
//  CommsDeck
//
//  UX-03: the exact-action approval inspector for the owner's gated Git actions (push or
//  publish, pull-request merge, branch delete, fetch).
//
//  Before any approval exists it shows the readable diff, destination, scope, risk and
//  expiry of the one `OwnerGitIntent` that would run (the SHA-256 fingerprint only binds). Deny is the default control: Return
//  and Escape both deny, keyboard focus starts on Deny, and Approve has no keyboard
//  shortcut, so it is never preselected. If the live action changes while this is open,
//  `GitHubModel.revalidatePendingApproval()` drops it and nothing runs.
//
//  VoiceOver reads each field as "label, value" and both buttons with a hint. The SEC-12
//  outbound disclosure is shown here too, for actions that send anything off this Mac.
//

import CommsDeckCore
import SwiftUI

struct ApprovalInspectorView: View {

    @ObservedObject var model: GitHubModel
    let pending: PendingOwnerApproval

    private enum Control: Hashable { case deny, approve }
    @FocusState private var focused: Control?

    private var inspection: OwnerApprovalInspection { pending.inspection }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review this exact action")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(inspection.summary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(inspection.fields(now: context.date), id: \.label) { field in
                        fieldRow(field.label, field.value)
                    }
                }
            }

            Text("Nothing is approved yet. Approve runs only this exact action. If it changes before you choose, it is dropped and not run.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let disclosure = pending.disclosure {
                OutboundDisclosureView(disclosure: disclosure)
            }

            HStack {
                Spacer()
                Button("Approve", role: .destructive) { model.approvePendingAction() }
                    .focused($focused, equals: .approve)
                    .accessibilityLabel("Approve")
                    .accessibilityHint("Runs only this exact action, once.")
                Button("Deny", role: .cancel) { model.denyPendingAction() }
                    .keyboardShortcut(.defaultAction)
                    .focused($focused, equals: .deny)
                    .accessibilityLabel("Deny")
                    .accessibilityHint("Closes without running anything. This is the default.")
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { focused = .deny }
        .onExitCommand { model.denyPendingAction() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Approval inspector")
    }

    private func fieldRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .leading)
            Text(value)
                .font(label == "Diff" ? .callout : .callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

extension View {
    /// Shows the approval inspector whenever `model` has a pending owner Git action.
    /// Dismissing the sheet any other way counts as Deny.
    func ownerApprovalInspector(model: GitHubModel) -> some View {
        sheet(item: Binding(get: { model.pendingApproval },
                            set: { if $0 == nil { model.denyPendingAction() } })) { pending in
            ApprovalInspectorView(model: model, pending: pending)
        }
    }
}
