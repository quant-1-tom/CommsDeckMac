import Foundation

/// The Mission Control dictation contract and its local CLI adapter.
public enum Voxtype {
    public enum DaemonState: String, Decodable {
        case idle, recording, streaming, transcribing, stopped
    }

    public enum Failure: String, LocalizedError {
        case missing = "Voxtype is not installed."
        case unavailable = "The Voxtype daemon is not running or reachable."
        case busy = "Voxtype is already recording or transcribing."
        case start = "Voxtype could not start dictation."
        case stop = "Voxtype could not transcribe the recording."
        case cancel = "Voxtype could not cancel the recording."
        case empty = "Voxtype did not detect any speech."
        case timeout = "Voxtype timed out while transcribing."

        public var errorDescription: String? { rawValue }
    }

    public static let statusArguments = ["status", "--format", "json"]
    public static let stopArguments = ["record", "stop", "--wait", "--json"]
    public static let cancelArguments = ["record", "cancel"]

    public static func startArguments(file: URL) -> [String] {
        ["record", "start", "--file=\(file.path)", "--no-auto-submit", "--no-smart-auto-submit"]
    }

    public static func daemonState(_ output: CommandOutput) -> DaemonState? {
        struct Status: Decodable {
            var alt: DaemonState
        }
        guard output.status == 0, !output.timedOut else { return nil }
        return try? JSONDecoder().decode(Status.self, from: Data(output.stdout.utf8)).alt
    }

    public static func transcript(_ output: CommandOutput) throws -> String {
        struct Reply: Decodable {
            var status: String
            var text: String?
        }
        if output.timedOut { throw Failure.timeout }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(output.stdout.utf8)) else {
            throw Failure.stop
        }
        switch (reply.status, output.status) {
        case ("empty", 3): throw Failure.empty
        case ("timeout", 4): throw Failure.timeout
        case ("ok", 0):
            guard let text = reply.text?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw Failure.stop
            }
            guard !text.isEmpty else { throw Failure.empty }
            return text
        default: throw Failure.stop
        }
    }

    public static func appending(_ transcript: String, to draft: String) -> String {
        guard !transcript.isEmpty else { return draft }
        let needsSpace = draft.last.map { !$0.isWhitespace } ?? false
        return draft + (needsSpace ? " " : "") + transcript
    }

    /// The executable and private output directory belong to this one recording.
    public struct Recording: Sendable {
        private let executable: URL
        private let directory: URL

        public static func start() throws -> Recording {
            let executable = CLIInstall.executable(named: "voxtype")
            let files = FileManager.default
            guard files.isExecutableFile(atPath: executable.path) else { throw Failure.missing }
            let status = Voxtype.run(executable, statusArguments)
            guard let state = daemonState(status), state != .stopped else { throw Failure.unavailable }
            guard state == .idle else { throw Failure.busy }

            let directory = files.temporaryDirectory.appendingPathComponent("commsdeck-voxtype-\(UUID())")
            do {
                try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
            } catch {
                throw Failure.start
            }
            let file = directory.appendingPathComponent("dictation.txt")
            let output = Voxtype.run(executable, startArguments(file: file))
            guard output.status == 0, !output.timedOut else {
                try? files.removeItem(at: directory)
                throw Failure.start
            }
            return Recording(executable: executable, directory: directory)
        }

        public func stop() throws -> String {
            defer { try? FileManager.default.removeItem(at: directory) }
            return try transcript(Voxtype.run(executable, stopArguments, timeout: 130))
        }

        public func cancel() throws {
            let output = Voxtype.run(executable, cancelArguments)
            guard output.status == 0, !output.timedOut else { throw Failure.cancel }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval = 5) -> CommandOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        return ProcessRunner.run(process, timeout: timeout)
    }
}
