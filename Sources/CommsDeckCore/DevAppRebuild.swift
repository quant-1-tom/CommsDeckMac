//
//  DevAppRebuild.swift
//  CommsDeckCore
//
//  When the running app is the copy `scripts/make-app.sh` writes into the repository
//  (`build/CommsDeck.app`), Reset rebuilds that copy from the source before restarting.
//  An installed app has no project folder beside it, so Reset only restarts.
//

import Foundation

public enum DevAppRebuild {

    public struct Failure: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The repository that produced `bundle`, when it is `<repository>/build/CommsDeck.app`
    /// and that repository still has `Package.swift` and `scripts/make-app.sh`.
    public static func sourceRoot(for bundle: URL, fileManager: FileManager = .default) -> URL? {
        let app = bundle.standardizedFileURL
        guard app.pathExtension == "app", app.lastPathComponent == "CommsDeck.app" else { return nil }
        let buildDir = app.deletingLastPathComponent()
        guard buildDir.lastPathComponent == "build" else { return nil }
        let root = buildDir.deletingLastPathComponent()
        let package = root.appendingPathComponent("Package.swift")
        let script = root.appendingPathComponent("scripts/make-app.sh")
        guard fileManager.isReadableFile(atPath: package.path),
              fileManager.isExecutableFile(atPath: script.path) else { return nil }
        return root
    }

    /// Runs `scripts/make-app.sh` in `sourceRoot`. The script replaces `build/CommsDeck.app`.
    public static func rebuild(sourceRoot: URL) throws {
        let script = sourceRoot.appendingPathComponent("scripts/make-app.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        process.currentDirectoryURL = sourceRoot
        var environment = ProcessInfo.processInfo.environment
        environment["SWIFTPM_FLAGS"] = "--disable-sandbox"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Read the output before waiting: a build that prints more than the pipe holds would
        // otherwise block on its own output and never finish.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard process.terminationStatus == 0 else {
            let detail = text.isEmpty ? "The build script stopped." : lastLines(text)
            throw Failure(message: "The app was not rebuilt. \(detail)")
        }
    }

    private static func lastLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).suffix(8).joined(separator: "\n")
    }
}
