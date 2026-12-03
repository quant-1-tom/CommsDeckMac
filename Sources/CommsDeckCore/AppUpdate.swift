//
//  AppUpdate.swift
//  CommsDeckCore
//
//  Finds the newest Comms Deck release on GitHub and installs it in place of the running app.
//
//  A release carries two files: `CommsDeck-<version>.dmg` (the app) and
//  `CommsDeck-<version>.dmg.sha256` (its checksum). The checksum catches a damaged or
//  cut-short download. It does not prove who published the release; only the owner's
//  GitHub account can publish one.
//

import CryptoKit
import Foundation

/// A release that can be installed.
public struct AppRelease: Equatable, Sendable {
    /// The version, such as "0.3.0".
    public let version: String
    public let diskImageURL: URL
    public let checksumURL: URL

    public init(version: String, diskImageURL: URL, checksumURL: URL) {
        self.version = version
        self.diskImageURL = diskImageURL
        self.checksumURL = checksumURL
    }
}

public enum AppUpdateError: LocalizedError, Equatable {
    case badFeed
    case missingFiles(String)
    case untrustedLink(String)
    case downloadFailed(Int)
    case checksumMismatch
    case diskImageFailed(String)
    case appNotFound
    case wrongApp(String)
    case notAnAppBundle
    case cannotReplace(String)

    public var errorDescription: String? {
        switch self {
        case .badFeed:
            return "The latest release could not be read from GitHub."
        case .missingFiles(let name):
            return "The latest release has no \(name) file."
        case .untrustedLink(let link):
            return "The release points at a download outside GitHub (\(link)), so it was not used."
        case .downloadFailed(let code):
            return "The download failed (GitHub answered \(code))."
        case .checksumMismatch:
            return "The download did not match its checksum, so it was not installed. Try again later."
        case .diskImageFailed(let detail):
            return "The update disk image could not be opened. \(detail)"
        case .appNotFound:
            return "The update disk image does not contain Comms Deck."
        case .wrongApp(let detail):
            return "The update is not the Comms Deck release that was expected. \(detail)"
        case .notAnAppBundle:
            return "Comms Deck is not running from its app, so it cannot replace itself. Open it from Applications to update."
        case .cannotReplace(let folder):
            return "Comms Deck cannot write to \(folder). Move it to a folder you own, such as Applications in your home folder, then try again."
        }
    }
}

public enum AppUpdate {

    /// The newest release of the Comms Deck repository.
    public static let feedURL = URL(string: "https://api.github.com/repos/quant-1-tom/CommsDeckMac/releases/latest")!

    /// The bundle identifier the app is packaged with (see scripts/make-app.sh).
    public static let bundleIdentifier = "local.commsdeck.mac"

    /// Hosts a release download may come from. Anything else is refused.
    static let trustedHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "github-releases.githubusercontent.com",
    ]

    // MARK: - Versions

    /// Whether `candidate` is a higher version than `current`, comparing numbers part by part.
    /// "0.10.0" is newer than "0.9.0". A version that cannot be read is never newer.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let new = numbers(in: candidate), let old = numbers(in: current) else { return false }
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0
            let b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    static func numbers(in version: String) -> [Int]? {
        let parts = version.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 4 else { return nil }
        var result: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0 >= "0" && $0 <= "9" }), let number = Int(part) else { return nil }
            result.append(number)
        }
        return result
    }

    // MARK: - Finding the release

    /// Reads the newest release from GitHub. Throws if GitHub cannot be reached or the release is incomplete.
    /// `allowLocalFiles` is for self-checks, which read a release from a file on disk.
    public static func latestRelease(feed: URL = feedURL, allowLocalFiles: Bool = false, session: URLSession = .shared) async throws -> AppRelease {
        var request = URLRequest(url: feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try requireSuccess(response)
        return try release(fromFeed: data, allowLocalFiles: allowLocalFiles)
    }

    /// Reads a release from GitHub's JSON. Both download links must be on GitHub over https.
    public static func release(fromFeed data: Data, allowLocalFiles: Bool = false) throws -> AppRelease {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            throw AppUpdateError.badFeed
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard numbers(in: version) != nil else { throw AppUpdateError.badFeed }

        let assets = json["assets"] as? [[String: Any]] ?? []
        func link(_ name: String) -> URL? {
            guard let asset = assets.first(where: { $0["name"] as? String == name }),
                  let text = asset["browser_download_url"] as? String else { return nil }
            return URL(string: text)
        }

        let imageName = diskImageName(for: version)
        guard let diskImage = link(imageName) else { throw AppUpdateError.missingFiles(imageName) }
        guard let checksum = link(imageName + ".sha256") else { throw AppUpdateError.missingFiles(imageName + ".sha256") }
        try requireTrusted(diskImage, allowLocalFiles: allowLocalFiles)
        try requireTrusted(checksum, allowLocalFiles: allowLocalFiles)
        return AppRelease(version: version, diskImageURL: diskImage, checksumURL: checksum)
    }

    static func diskImageName(for version: String) -> String {
        "CommsDeck-\(version).dmg"
    }

    static func requireTrusted(_ url: URL, allowLocalFiles: Bool) throws {
        if allowLocalFiles && url.isFileURL { return }
        guard url.scheme == "https", let host = url.host, trustedHosts.contains(host) else {
            throw AppUpdateError.untrustedLink(url.absoluteString)
        }
    }

    static func requireSuccess(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else { throw AppUpdateError.downloadFailed(http.statusCode) }
    }

    // MARK: - Checksums

    /// The digest for `diskImageName` in a `shasum -a 256` file, or nil if the file does not list it.
    public static func expectedDigest(fromChecksumFile text: String, diskImageName: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            var name = String(parts[1])
            if name.hasPrefix("*") { name.removeFirst() }
            let digest = parts[0].lowercased()
            guard name == diskImageName,
                  digest.count == 64,
                  digest.allSatisfy({ $0.isHexDigit }) else { continue }
            return digest
        }
        return nil
    }

    /// The SHA-256 of a file, as lowercase hex.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Installing

    /// Downloads the release, checks it, and replaces the app at `appURL` with it.
    /// The running app keeps going until the new copy is in place. The caller restarts the app.
    public static func install(_ release: AppRelease, replacing appURL: URL, session: URLSession = .shared) async throws {
        guard appURL.pathExtension == "app" else { throw AppUpdateError.notAnAppBundle }
        let fileManager = FileManager.default
        let parent = appURL.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path), fileManager.isWritableFile(atPath: appURL.path) else {
            throw AppUpdateError.cannotReplace(parent.path)
        }

        let work = fileManager.temporaryDirectory
            .appendingPathComponent("CommsDeck-update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        let image = work.appendingPathComponent("update.dmg")
        let checksum = work.appendingPathComponent("update.dmg.sha256")
        try await download(release.diskImageURL, to: image, session: session)
        try await download(release.checksumURL, to: checksum, session: session)

        let checksumText = try String(contentsOf: checksum, encoding: .utf8)
        guard let expected = expectedDigest(fromChecksumFile: checksumText, diskImageName: release.diskImageURL.lastPathComponent),
              try sha256(of: image) == expected else {
            throw AppUpdateError.checksumMismatch
        }

        let mountPoint = work.appendingPathComponent("mounted", isDirectory: true)
        let mounted = try DiskImage.attach(image, mountPoint: mountPoint)
        defer { DiskImage.detach(mounted) }

        let source = mounted.appendingPathComponent("CommsDeck.app", isDirectory: true)
        guard fileManager.fileExists(atPath: source.path) else { throw AppUpdateError.appNotFound }
        try requireRelease(source, version: release.version)

        // A copy beside the old app, on the same disk, so the swap is a rename.
        let staged = parent.appendingPathComponent(".CommsDeck-update-\(UUID().uuidString).app", isDirectory: true)
        defer { try? fileManager.removeItem(at: staged) }
        try runTool("/usr/bin/ditto", [source.path, staged.path])
        _ = try fileManager.replaceItemAt(appURL, withItemAt: staged)
    }

    static func download(_ url: URL, to destination: URL, session: URLSession) async throws {
        let (temporary, response) = try await session.download(from: url)
        try requireSuccess(response)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    /// Checks that the app in the disk image is the Comms Deck build the release names.
    static func requireRelease(_ app: URL, version: String) throws {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AppUpdateError.wrongApp("The app has no readable Info.plist.")
        }
        guard plist["CFBundleIdentifier"] as? String == bundleIdentifier else {
            throw AppUpdateError.wrongApp("The bundle identifier is different.")
        }
        guard plist["CFBundleShortVersionString"] as? String == version else {
            throw AppUpdateError.wrongApp("The app says it is version \(plist["CFBundleShortVersionString"] as? String ?? "unknown").")
        }
    }

    /// Runs a system tool and returns what it printed. Throws with a short reason if it fails.
    @discardableResult
    public static func runTool(_ path: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason = String(decoding: errorText, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(200)
            throw AppUpdateError.diskImageFailed(String(reason))
        }
        return data
    }
}

/// Opens and closes the update disk image.
enum DiskImage {

    /// Mounts the image read-only, without showing it in Finder, and returns where it is mounted.
    static func attach(_ image: URL, mountPoint: URL) throws -> URL {
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let output = try AppUpdate.runTool("/usr/bin/hdiutil", [
            "attach", "-plist", "-nobrowse", "-readonly", "-noautoopen",
            "-mountpoint", mountPoint.path, image.path,
        ])
        guard let plist = try? PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let path = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw AppUpdateError.diskImageFailed("")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Unmounts the image. Failure is ignored: the temporary folder is removed either way.
    static func detach(_ mounted: URL) {
        if (try? AppUpdate.runTool("/usr/bin/hdiutil", ["detach", "-quiet", mounted.path])) == nil {
            _ = try? AppUpdate.runTool("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mounted.path])
        }
    }
}
