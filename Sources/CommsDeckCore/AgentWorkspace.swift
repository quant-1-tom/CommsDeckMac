//
//  AgentWorkspace.swift
//  CommsDeckCore
//
//  The folder Grok works in when its file or shell tools are on. By default it is
//  Grok's own folder inside the app. The owner can point it at any folder, for example
//  a code project. The choice is stored in `config/workspace-grok.txt` under the app
//  folder, so it stays on this Mac and is never part of the code.
//

import Foundation

public enum AgentWorkspace {

    /// The file that holds the chosen folder for Grok.
    public static func grokSettingFile(root: URL) -> URL {
        root.appendingPathComponent("config/workspace-grok.txt")
    }

    /// Grok's default folder, used when no folder has been chosen (or the chosen one is gone).
    public static func defaultGrokFolder(root: URL) -> URL {
        root.appendingPathComponent("agents/grok/workspace", isDirectory: true)
    }

    /// The folder Grok works in now.
    public static func grokFolder(root: URL) -> URL {
        if let text = try? String(contentsOf: grokSettingFile(root: root), encoding: .utf8) {
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var isDirectory: ObjCBool = false
            if !path.isEmpty,
               FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return defaultGrokFolder(root: root)
    }

    /// Whether Grok is using its default folder.
    public static func isDefaultGrokFolder(root: URL) -> Bool {
        grokFolder(root: root).standardizedFileURL == defaultGrokFolder(root: root).standardizedFileURL
    }

    /// Chooses the folder for Grok, or `nil` to go back to the default.
    public static func setGrokFolder(_ folder: URL?, root: URL) throws {
        let file = grokSettingFile(root: root)
        guard let folder else {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try folder.standardizedFileURL.path.write(to: file, atomically: true, encoding: .utf8)
    }
}
