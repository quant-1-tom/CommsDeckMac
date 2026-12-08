//
//  main.swift
//  CommsDeckSelfTest
//
//  Runs every self-check and exits with status 1 if any of them fails.
//
//  Usage:  swift run CommsDeckSelfTest
//

import CommsDeckCore
import Foundation

if CommandLine.arguments.contains("--live-update") {
    exit(runLiveUpdateCheck())
}

if let index = CommandLine.arguments.firstIndex(of: "--local-state-probe") {
    exit(runLocalStateProbe(Array(CommandLine.arguments[(index + 1)...])))
}

if let index = CommandLine.arguments.firstIndex(of: "--event-store-probe") {
    exit(runEventStoreProbe(Array(CommandLine.arguments[(index + 1)...])))
}

if CommandLine.arguments.contains("--live-grok") {
    exit(runLiveGrokCheck())
}

if CommandLine.arguments.contains("--voxtype") {
    exit(runChecks(voxtypeChecks) == 0 ? 0 : 1)
}

if CommandLine.arguments.contains("--demo-features") {
    exit(runChecks(demoFeatureChecks) == 0 ? 0 : 1)
}

// Results are cached per commit in `.build/commsdeck-selfcheck.json`. With `--if-changed`,
// a clean tree whose commit already passed is not checked again.
let packageFolder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let isPackageRoot = FileManager.default.fileExists(atPath: packageFolder.appendingPathComponent("Package.swift").path)
let gitBefore = isPackageRoot ? GitStatusSummary.read(folder: packageFolder.path, timeout: 10) : nil
let cache = SelfCheckCache(folder: packageFolder)
if CommandLine.arguments.contains("--if-changed"), let record = cache.load(), record.covers(gitBefore) {
    print("Self-checks already passed at \(record.commit.prefix(7)) on a clean tree (\(record.passed) checks). Skipped; run without --if-changed to force.")
    exit(0)
}

let existingChecks = mailboxChecks + mcpChecks + systemChecks + seatConfigurationChecks + grokChecks + dispatchChecks + codexChecks + claudeChecks + workspaceChecks + githubChecks + gitChecks + agentGitHubChecks + agentAccessChecks + sandboxEnforcementChecks + shellPolicyChecks + policySchemaChecks + credentialBrokerChecks + policyInheritanceChecks + actionPolicyBrokerChecks + actionGateChecks + pilotChecks + resetChecks + repositoryContextChecks + versionChecks + updateChecks + messageDeleteChecks + agentOrderChecks + replyTimeLimitChecks + warpCoreChecks + taskChecks + schedulerChecks + attachmentChecks + subagentChecks + accountUsageChecks + contextUsageChecks + cancellationChecks + briefingChecks + accountSignInChecks + installCommandChecks + standingStateChecks
let allChecks = existingChecks + orbitalProgressChecks + orbitalMemoryChecks + vibeChecks + devinChecks + agentMapChecks + pullRequestReviewChecks + orbitalChoiceChecks + ownerGitApprovalChecks + adversarialDenialChecks + localStateChecks + outboundDisclosureChecks + eventStoreChecks + stdinPipeChecks + agentProtocolChecks + statusVocabularyChecks + approvalInspectorChecks + backupChecks + diagnosticsChecks + retentionChecks + warpGraphChecks + warpInspectorChecks + composerReceiptChecks + traceTimelineChecks + settingsChecks + commandPaletteChecks + browserChecks + socialMediaChecks + pageAgentChecks + researchChecks + sidebarOrderChecks + demoFeatureChecks
let failures = runChecks(allChecks + voxtypeChecks)
if let commit = gitBefore?.commit {
    // A tree that changed during the run is recorded as not clean, so it is never reused.
    let gitAfter = GitStatusSummary.read(folder: packageFolder.path, timeout: 10)
    let clean = gitBefore?.isClean == true && gitAfter == gitBefore
    try? cache.save(SelfCheckRecord(commit: commit, clean: clean, passed: allChecks.count + voxtypeChecks.count - failures, failed: failures))
}
exit(failures == 0 ? 0 : 1)
