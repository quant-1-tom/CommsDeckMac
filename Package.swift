// swift-tools-version:5.9
//
// Package.swift
// CommsDeckMac
//
// Build description for the macOS rewrite of comms-deck.
//
// Targets:
//   CommsDeckCore      - the mailbox (notes on disk) and the MCP server. No UI.
//   CommsDeck          - the small macOS app window, plus the `--mcp` entry point.
//   CommsDeckSelfTest  - self-checks for the core. Run with `swift run CommsDeckSelfTest`.
//
// Build with `swift build`. Package the app with `scripts/make-app.sh`.
//
// The self-checks are a plain executable rather than an XCTest target on purpose:
// the Command Line Tools (without full Xcode) cannot run XCTest or Swift Testing.
// They can move to XCTest once full Xcode is installed.

import PackageDescription

let package = Package(
    name: "CommsDeckMac",
    platforms: [
        // Foundation and SwiftUI APIs used here (defaultSize, Timer, etc.) need macOS 13.
        .macOS(.v13)
    ],
    products: [
        .executable(name: "CommsDeck", targets: ["CommsDeck"]),
    ],
    targets: [
        // The mailbox and the MCP server. Kept free of any UI code so it can be
        // tested without a window and reused by other front ends later.
        // DATA-02: `EventStore` links the system libsqlite3 (no package dependency).
        .target(
            name: "CommsDeckCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),

        // The macOS app. Run with no arguments for the window, or with `--mcp`
        // to act as the stdio MCP server that an agent launches.
        .executableTarget(
            name: "CommsDeck",
            dependencies: ["CommsDeckCore"]
        ),

        // Self-checks for the core. Exits with status 1 if any check fails.
        .executableTarget(
            name: "CommsDeckSelfTest",
            dependencies: ["CommsDeckCore"]
        ),
    ]
)
