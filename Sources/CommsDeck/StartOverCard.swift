//
//  StartOverCard.swift
//  CommsDeck
//
//  The "Start over" card on the Settings screen (UI-10). Reset is two steps: the button opens
//  a preview of exactly what `AppReset` would remove and what it keeps, measured from disk,
//  with Cancel as the default. Only "Continue to Reset" there asks the view model, which
//  shows its own final confirmation before anything is deleted.
//

import CommsDeckCore
import SwiftUI

/// One item `AppReset` would remove, as found on disk when the preview was made.
struct ResetPreviewItem: Identifiable, Equatable {
    let path: String
    let exists: Bool
    let bytes: Int64
    var id: String { path }

    var status: String {
        exists ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) : "not present"
    }

    /// Reads `AppReset.removedItems` under `root`. Reads only; links are not followed.
    static func preview(root: URL, fileManager: FileManager = .default) -> [ResetPreviewItem] {
        AppReset.removedItems.map { item in
            let url = root.appendingPathComponent(item)
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
                return ResetPreviewItem(path: item, exists: false, bytes: 0)
            }
            if attributes[.type] as? FileAttributeType != .typeDirectory {
                return ResetPreviewItem(path: item, exists: true, bytes: (attributes[.size] as? NSNumber)?.int64Value ?? 0)
            }
            var total: Int64 = 0
            let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
            if let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: keys) {
                for case let file as URL in walker {
                    guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                    total += Int64(values.fileSize ?? 0)
                }
            }
            return ResetPreviewItem(path: item, exists: true, bytes: total)
        }
    }
}

/// View-local state for the reset preview, held in an ObservableObject because `@State`
/// needs the SwiftUI macro plugin this package does not build with.
final class ResetPreviewState: ObservableObject {
    @Published var showing = false
    @Published var items: [ResetPreviewItem]?
}

struct StartOverCard: View {

    let onReset: () -> Void
    /// The running copy is the one in the project folder, so Reset rebuilds it first.
    let rebuildsFromSource: Bool
    /// True while that rebuild is running.
    let isRebuilding: Bool
    /// Comms Deck's data folder, measured for the reset preview. Nil hides the sizes.
    var root: URL? = nil
    /// Offers a backup from inside the preview, when available.
    var onBackUp: (() -> Void)? = nil

    @StateObject private var preview = ResetPreviewState()

    private var consequence: String {
        rebuildsFromSource
            ? "Clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, rebuilds this app from the project folder, then restarts. Your Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub sign-ins and installed tools are kept, and your project folders are not touched."
            : "Clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, then restarts Comms Deck. Your Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub sign-ins and installed tools are kept, and your project folders are not touched."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start over")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(consequence)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Cannot be undone, except from a backup made beforehand.")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
            if isRebuilding {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Rebuilding Comms Deck from the project folder\u{2026}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Button("Review Reset\u{2026}", role: .destructive) { preview.items = nil; preview.showing = true }
                .buttonStyle(.bordered)
                .disabled(isRebuilding)
                .accessibilityHint("Shows what Reset removes and keeps. Nothing is deleted until you confirm twice.")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(DeckTheme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(DeckTheme.subtleBorder, lineWidth: 1)
        )
        .sheet(isPresented: $preview.showing) {
            ResetPreviewSheet(
                state: preview,
                root: root,
                consequence: consequence,
                onCancel: { preview.showing = false },
                onBackUp: onBackUp.map { backUp in { preview.showing = false; DispatchQueue.main.async(execute: backUp) } },
                onContinue: {
                    preview.showing = false
                    // The view model's alert is the final confirmation; open it after the sheet closes.
                    DispatchQueue.main.async(execute: onReset)
                }
            )
        }
    }
}

/// The reset preview. Cancel is the Escape action; Continue only opens the final
/// confirmation, it deletes nothing itself.
struct ResetPreviewSheet: View {

    @ObservedObject var state: ResetPreviewState
    let root: URL?
    let consequence: String
    let onCancel: () -> Void
    let onBackUp: (() -> Void)?
    let onContinue: () -> Void

    private var items: [ResetPreviewItem]? { state.items }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reset preview")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Text(consequence)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Text("Will be removed")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { item in
                        HStack {
                            Image(systemName: item.exists ? "trash" : "minus.circle")
                                .foregroundStyle(item.exists ? Color.red : Color.secondary)
                                .accessibilityHidden(true)
                            Text(item.path).font(.system(.callout, design: .monospaced))
                            Spacer()
                            Text(items == nil ? (root == nil ? "listed" : "measuring\u{2026}") : item.status)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(item.path), \(items == nil ? "will be removed if present" : item.exists ? "will be removed, \(item.status)" : "not present")")
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 240)
            Text("Copies of attachments delivered into agent workspaces are removed too.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Kept")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Sign-in folders (grok, codex, github and the other agents\u{2019}), installed tools, GitHub repository list, agent order, other settings, and your project folders.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Text("Removal is an ordinary delete, not a secure erase. On APFS, rely on FileVault.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                if let onBackUp {
                    Button("Back Up First\u{2026}", action: onBackUp)
                        .accessibilityHint("Closes this preview and saves a backup. Nothing is deleted.")
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Continue to Reset\u{2026}", role: .destructive, action: onContinue)
                    .accessibilityHint("Opens a final confirmation. Nothing is deleted until you confirm there.")
            }
        }
        .padding(20)
        .frame(width: 520)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reset preview")
        .task {
            guard let root else { return }
            state.items = await Task.detached { ResetPreviewItem.preview(root: root) }.value
        }
    }

    private var rows: [ResetPreviewItem] {
        items ?? AppReset.removedItems.map { ResetPreviewItem(path: $0, exists: false, bytes: 0) }
    }
}
