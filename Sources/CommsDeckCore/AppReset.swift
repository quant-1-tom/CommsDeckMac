//
//  AppReset.swift
//  CommsDeckCore
//
//  "Start over": clears what Comms Deck itself keeps about messages, agents and settings,
//  so the app can be handed to an agent for a clean run. The list below is the whole of
//  what a reset removes. Sign-in folders (`grok`, `codex`, `github`) and the installed
//  tools are never listed, and the owner's project folders are not inside this folder.
//

import Foundation

public enum AppReset {

    /// Items under the app folder that a reset removes, each named on purpose (no wildcards).
    public static let removedItems = [
        "log",
        "inbox",
        "delivered",
        "seats",
        "reasoning",
        "attachments",
        "subagents",
        "agents",
        "config/tools",
        "config/sessions",
        "config/context",
        AccountUsageStore.path,
        "config/pilot.json",
        "config/orbit-budget.json",
        "config/pilot-handover-addendum.json",
        PilotMigration.markerPath,
        "config/workspace-grok.txt",
    ]

    /// Removes the listed items under `root`. Returns the ones that existed and were removed.
    @discardableResult
    public static func run(root: URL, fileManager: FileManager = .default) throws -> [String] {
        var removed: [String] = []
        // Copies delivered to agents' workspaces, including a workspace outside this folder.
        // If some could not be removed, the attachment store keeps their records for a retry.
        let attachments = try AttachmentStore(root: root, fileManager: fileManager).removeAll()
        for item in removedItems {
            if item == AttachmentStore.folderName, !attachments.complete { continue }
            let url = root.appendingPathComponent(item)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            try fileManager.removeItem(at: url)
            removed.append(item)
        }
        return removed
    }
}
