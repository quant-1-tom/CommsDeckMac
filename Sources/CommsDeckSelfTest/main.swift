//
//  main.swift
//  CommsDeckSelfTest
//
//  Runs every self-check and exits with status 1 if any of them fails.
//
//  Usage:  swift run CommsDeckSelfTest
//

import Foundation

if CommandLine.arguments.contains("--live-update") {
    exit(runLiveUpdateCheck())
}

if CommandLine.arguments.contains("--live-grok") {
    exit(runLiveGrokCheck())
}

let failures = runChecks(mailboxChecks + mcpChecks + systemChecks + seatConfigurationChecks + grokChecks + dispatchChecks + codexChecks + claudeChecks + vibeDevinChecks + workspaceChecks + githubChecks + gitChecks + agentGitHubChecks + resetChecks + repositoryContextChecks + versionChecks + updateChecks + messageDeleteChecks + agentOrderChecks + replyTimeLimitChecks + warpCoreChecks + taskChecks)
exit(failures == 0 ? 0 : 1)
