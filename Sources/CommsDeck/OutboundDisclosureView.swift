//
//  OutboundDisclosureView.swift
//  CommsDeck
//
//  Renders an `OutboundDisclosure` on the control the owner uses before approving an
//  action (the composer's Send, GitHub push and pull-request actions). SEC-12.
//
//  Every line is shown, not tucked behind a disclosure arrow: cloud inference, tool
//  destinations, attachment previews, what stays on this Mac, and the provider caveat.
//

import CommsDeckCore
import SwiftUI

struct OutboundDisclosureView: View {
    let disclosure: OutboundDisclosure

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(disclosure.headline, systemImage: disclosure.lines(.cloudInference).isEmpty ? "lock.fill" : "icloud.and.arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(disclosure.lines(.cloudInference).isEmpty ? Color.secondary : Color.orange)
            ForEach(disclosure.lines) { line in
                Label {
                    Text(line.text)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: Self.symbol(line.kind))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DeckTheme.cardBackground))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("What leaves this Mac")
    }

    static func symbol(_ kind: OutboundDisclosure.Kind) -> String {
        switch kind {
        case .cloudInference: return "cloud"
        case .toolDestination: return "arrow.up.right.square"
        case .attachment: return "paperclip"
        case .localOnly: return "internaldrive"
        case .providerCaveat: return "exclamationmark.triangle"
        }
    }
}
