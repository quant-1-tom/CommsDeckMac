//
//  UpdateChecks.swift
//  CommsDeckSelfTest
//
//  Checks for updates: version order, reading a release, checksums, and installing over an
//  old app. The install checks make a real disk image with hdiutil, in a temporary folder.
//  No network is used: the release is read from a file on disk.
//

import CommsDeckCore
import Foundation

private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

/// Runs an async operation to the end and returns its value. The self-checks are synchronous.
private func awaitValue<T>(_ work: @escaping () async throws -> T) throws -> T {
    let box = ResultBox<T>()
    let finished = DispatchSemaphore(value: 0)
    Task {
        do {
            box.result = .success(try await work())
        } catch {
            box.result = .failure(error)
        }
        finished.signal()
    }
    finished.wait()
    return try box.result!.get()
}

private func makeUpdateFolder(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-update-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Writes a minimal Comms Deck app bundle that says it is `version`.
private func makeAppBundle(at app: URL, version: String, marker: String) throws {
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleIdentifier": AppUpdate.bundleIdentifier,
        "CFBundleName": "CommsDeck",
        "CFBundleExecutable": "CommsDeck",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": "1",
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    try marker.write(to: contents.appendingPathComponent("MacOS/marker.txt"), atomically: true, encoding: .utf8)
}

private func versionInBundle(_ app: URL) throws -> String {
    let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    return plist?["CFBundleShortVersionString"] as? String ?? "none"
}

/// A release feed like GitHub's, with both assets pointing at files in `folder`.
private func writeFeed(in folder: URL, tag: String, imageName: String, imageLink: String, checksumLink: String) throws -> URL {
    let feed: [String: Any] = [
        "tag_name": tag,
        "assets": [
            ["name": imageName, "browser_download_url": imageLink],
            ["name": imageName + ".sha256", "browser_download_url": checksumLink],
        ],
    ]
    let url = folder.appendingPathComponent("feed.json")
    try JSONSerialization.data(withJSONObject: feed).write(to: url)
    return url
}

private func expectInstallError(_ expected: AppUpdateError, _ body: @escaping () async throws -> Void) throws {
    do {
        try awaitValue(body)
    } catch let error as AppUpdateError {
        try expectEqual(error, expected, "install error")
        return
    }
    throw CheckFailure(message: "expected \(expected), but nothing was thrown")
}

let updateChecks: [Check] = [

    Check(name: "update: a higher version is newer, compared by number") {
        try expect(AppUpdate.isNewer("0.3.0", than: "0.2.0"), "later minor")
        try expect(AppUpdate.isNewer("0.10.0", than: "0.9.0"), "ten is more than nine")
        try expect(AppUpdate.isNewer("1.0", than: "0.9.9"), "a short version still compares")
        try expect(!AppUpdate.isNewer("0.3.0", than: "0.3.0"), "same is not newer")
        try expect(!AppUpdate.isNewer("1.0", than: "1.0.0"), "missing parts count as zero")
        try expect(!AppUpdate.isNewer("0.2.0", than: "0.3.0"), "older is not newer")
        try expect(!AppUpdate.isNewer("0.3.0-beta", than: "0.2.0"), "a version that cannot be read is never newer")
        try expect(!AppUpdate.isNewer("0.3.0", than: "Development build"), "a development build reads as not a version")
    },

    Check(name: "update: a release is read from GitHub's feed, with its two files") {
        let feed = Data("""
        {"tag_name":"v0.3.0","assets":[
          {"name":"CommsDeck-0.3.0.dmg","browser_download_url":"https://github.com/quant-1-tom/CommsDeckMac/releases/download/v0.3.0/CommsDeck-0.3.0.dmg"},
          {"name":"CommsDeck-0.3.0.dmg.sha256","browser_download_url":"https://github.com/quant-1-tom/CommsDeckMac/releases/download/v0.3.0/CommsDeck-0.3.0.dmg.sha256"}
        ]}
        """.utf8)
        let release = try AppUpdate.release(fromFeed: feed)
        try expectEqual(release.version, "0.3.0", "version without the v")
        try expectEqual(release.diskImageURL.lastPathComponent, "CommsDeck-0.3.0.dmg", "disk image")
        try expectEqual(release.checksumURL.lastPathComponent, "CommsDeck-0.3.0.dmg.sha256", "checksum")
    },

    Check(name: "update: a release missing its checksum is refused, not installed unchecked") {
        let feed = Data("""
        {"tag_name":"v0.3.0","assets":[
          {"name":"CommsDeck-0.3.0.dmg","browser_download_url":"https://github.com/quant-1-tom/CommsDeckMac/releases/download/v0.3.0/CommsDeck-0.3.0.dmg"}
        ]}
        """.utf8)
        do {
            _ = try AppUpdate.release(fromFeed: feed)
            throw CheckFailure(message: "a release without a checksum was accepted")
        } catch let error as AppUpdateError {
            try expectEqual(error, .missingFiles("CommsDeck-0.3.0.dmg.sha256"), "names the missing file")
        }
    },

    Check(name: "update: a download link outside GitHub is refused") {
        let feed = Data("""
        {"tag_name":"v0.3.0","assets":[
          {"name":"CommsDeck-0.3.0.dmg","browser_download_url":"https://example.com/CommsDeck-0.3.0.dmg"},
          {"name":"CommsDeck-0.3.0.dmg.sha256","browser_download_url":"https://example.com/CommsDeck-0.3.0.dmg.sha256"}
        ]}
        """.utf8)
        do {
            _ = try AppUpdate.release(fromFeed: feed)
            throw CheckFailure(message: "a link outside GitHub was accepted")
        } catch is AppUpdateError {
            // expected
        }
        do {
            _ = try AppUpdate.release(fromFeed: Data("{\"tag_name\":\"v0.3.0\",\"assets\":[]}".utf8))
            throw CheckFailure(message: "an empty release was accepted")
        } catch is AppUpdateError {
            // expected
        }
    },

    Check(name: "update: the checksum is read for the right file only") {
        let text = """
        ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789  CommsDeck-0.3.0.dmg
        1111111111111111111111111111111111111111111111111111111111111111  CommsDeck-0.2.0.dmg
        """
        try expectEqual(
            AppUpdate.expectedDigest(fromChecksumFile: text, diskImageName: "CommsDeck-0.3.0.dmg"),
            "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
            "lower-cased, right file"
        )
        try expect(AppUpdate.expectedDigest(fromChecksumFile: text, diskImageName: "CommsDeck-0.4.0.dmg") == nil, "not listed, nil")
        try expect(AppUpdate.expectedDigest(fromChecksumFile: "short  CommsDeck-0.3.0.dmg", diskImageName: "CommsDeck-0.3.0.dmg") == nil, "a short digest is refused")
    },

    Check(name: "update: a file's SHA-256 matches the known digest") {
        let folder = try makeUpdateFolder("digest")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("abc.txt")
        try "abc".write(to: file, atomically: true, encoding: .utf8)
        try expectEqual(
            try AppUpdate.sha256(of: file),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "SHA-256 of \"abc\""
        )
    },

    Check(name: "update: installing a release replaces the old app with the new one, and nothing else") {
        let folder = try makeUpdateFolder("install")
        defer { try? FileManager.default.removeItem(at: folder) }

        // The release: a disk image holding CommsDeck.app 0.3.0, its checksum, and a feed.
        let shipped = folder.appendingPathComponent("shipped", isDirectory: true)
        try FileManager.default.createDirectory(at: shipped, withIntermediateDirectories: true)
        try makeAppBundle(at: shipped.appendingPathComponent("CommsDeck.app"), version: "0.3.0", marker: "new")
        let image = folder.appendingPathComponent("CommsDeck-0.3.0.dmg")
        _ = try AppUpdate.runTool("/usr/bin/hdiutil", [
            "create", "-quiet", "-volname", "CommsDeck 0.3.0", "-srcfolder", shipped.path, "-ov", "-format", "UDZO", image.path,
        ])
        let digest = try AppUpdate.sha256(of: image)
        let checksum = folder.appendingPathComponent("CommsDeck-0.3.0.dmg.sha256")
        try "\(digest)  CommsDeck-0.3.0.dmg\n".write(to: checksum, atomically: true, encoding: .utf8)
        let feed = try writeFeed(
            in: folder, tag: "v0.3.0", imageName: "CommsDeck-0.3.0.dmg",
            imageLink: image.absoluteString, checksumLink: checksum.absoluteString
        )

        // The installed app: 0.2.0, in a folder of its own, with a file beside it that must survive.
        let installed = folder.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        let target = installed.appendingPathComponent("CommsDeck.app")
        try makeAppBundle(at: target, version: "0.2.0", marker: "old")
        try "keep".write(to: installed.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let release = try awaitValue { try await AppUpdate.latestRelease(feed: feed, allowLocalFiles: true) }
        try expectEqual(release.version, "0.3.0", "release read from the feed")
        try awaitValue { try await AppUpdate.install(release, replacing: target) }

        try expectEqual(try versionInBundle(target), "0.3.0", "the app is now 0.3.0")
        let marker = try String(contentsOf: target.appendingPathComponent("Contents/MacOS/marker.txt"), encoding: .utf8)
        try expectEqual(marker, "new", "the new copy is in place, not the old one")
        try expectEqual(try String(contentsOf: installed.appendingPathComponent("notes.txt"), encoding: .utf8), "keep", "files beside the app are kept")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: installed.path)
            .filter { $0.hasPrefix(".CommsDeck-update") }
        try expect(leftovers.isEmpty, "no half-copied app is left behind: \(leftovers)")
    },

    Check(name: "update: a download that does not match its checksum is not installed") {
        let folder = try makeUpdateFolder("badsum")
        defer { try? FileManager.default.removeItem(at: folder) }

        let shipped = folder.appendingPathComponent("shipped", isDirectory: true)
        try FileManager.default.createDirectory(at: shipped, withIntermediateDirectories: true)
        try makeAppBundle(at: shipped.appendingPathComponent("CommsDeck.app"), version: "0.3.0", marker: "new")
        let image = folder.appendingPathComponent("CommsDeck-0.3.0.dmg")
        _ = try AppUpdate.runTool("/usr/bin/hdiutil", [
            "create", "-quiet", "-volname", "CommsDeck 0.3.0", "-srcfolder", shipped.path, "-ov", "-format", "UDZO", image.path,
        ])
        let checksum = folder.appendingPathComponent("CommsDeck-0.3.0.dmg.sha256")
        try "\(String(repeating: "0", count: 64))  CommsDeck-0.3.0.dmg\n".write(to: checksum, atomically: true, encoding: .utf8)
        let feed = try writeFeed(
            in: folder, tag: "v0.3.0", imageName: "CommsDeck-0.3.0.dmg",
            imageLink: image.absoluteString, checksumLink: checksum.absoluteString
        )

        let installed = folder.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        let target = installed.appendingPathComponent("CommsDeck.app")
        try makeAppBundle(at: target, version: "0.2.0", marker: "old")

        let release = try awaitValue { try await AppUpdate.latestRelease(feed: feed, allowLocalFiles: true) }
        try expectInstallError(.checksumMismatch) {
            try await AppUpdate.install(release, replacing: target)
        }
        try expectEqual(try versionInBundle(target), "0.2.0", "the installed app is untouched")
    },

    Check(name: "update: an app that is not an .app bundle is not replaced") {
        let folder = try makeUpdateFolder("notbundle")
        defer { try? FileManager.default.removeItem(at: folder) }
        let release = AppRelease(
            version: "0.3.0",
            diskImageURL: folder.appendingPathComponent("missing.dmg"),
            checksumURL: folder.appendingPathComponent("missing.sha256")
        )
        try expectInstallError(.notAnAppBundle) {
            try await AppUpdate.install(release, replacing: folder.appendingPathComponent("swift-run-binary"))
        }
    },
]

/// `--live-update`: reads the real GitHub release, downloads it, and installs it over a 0.2.0
/// stand-in in a temporary folder. The running app is not touched. Needs network access.
func runLiveUpdateCheck() -> Int32 {
    do {
        let folder = try makeUpdateFolder("live")
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("CommsDeck.app")
        try makeAppBundle(at: target, version: "0.2.0", marker: "old")

        let release = try awaitValue { try await AppUpdate.latestRelease() }
        print("Latest release on GitHub: \(release.version)")
        print("Installing it over a 0.2.0 stand-in at \(target.path)")
        try awaitValue { try await AppUpdate.install(release, replacing: target) }
        let installed = try versionInBundle(target)
        print("Installed app says version \(installed)")
        return installed == release.version ? 0 : 1
    } catch {
        print("Live update check failed: \(error.localizedDescription)")
        return 1
    }
}
