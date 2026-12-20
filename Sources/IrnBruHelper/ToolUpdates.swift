import AppKit
import IrnBruCore
import LocalAuthentication
import IrnBruAuthorization
import IrnBruInstallation
import IrnBruUI

@MainActor final class ToolUpdates {
    private let installer: InstallationClient
    private let store = VaultStore(service: "dev.mxcl.irnbru.update-policy")
    private var preferences = UpdatePreferences()
    private var startupError: Error?
    private var busy = false
    private var timer: Timer?
    init(installer: InstallationClient) {
        self.installer = installer
        do {
            if let data = try store.read("preferences") { preferences = try JSONDecoder().decode(UpdatePreferences.self, from: data) }
        } catch { startupError = error }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.automaticUpdate() }
        }
    }
    func snapshot(tool: String = "gh", installedOnly: Bool = false) async throws -> Data {
        if let startupError { throw startupError }
        let state = try await installer.state(tool: tool, installedOnly: installedOnly)
        var snapshot = UpdateSnapshot(installation: state, preferences: preferences)
        if let installed = state.installed,
           let major = MajorUpgradePolicy.initialMajor(installed: installed.version, candidate: state.candidate.version) {
            snapshot.majorUpgradeDeadline = MajorUpgradePolicy.deadline(package: tool, major: major, catalogDate: nil).timeIntervalSince1970
        }
        return try JSONEncoder().encode(snapshot)
    }
    func configure(_ data: Data, expected: UUID) async throws {
        if let startupError { throw startupError }
        guard data.count <= 4096, expected == preferences.revision else { throw InstallError.message("Update settings changed. Refresh before editing.") }
        // A dispatched update is an already-authorized operation. Don't claim a
        // toggle can retroactively cancel it after the privileged service starts.
        guard !busy else { throw InstallError.message("An update is in progress. Retry this change when it finishes.") }
        let requested = try JSONDecoder().decode(UpdatePreferences.self, from: data)
        let next = UpdatePreferences(automaticDefault: requested.automaticDefault, ghOverride: requested.ghOverride, awsOverride: requested.awsOverride)
        if next.requiresAuthentication(replacing: preferences) {
            let context = LAContext()
            let biometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
            let policy: LAPolicy = biometrics || context.biometryType != .none ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
            guard try await context.evaluatePolicy(policy, localizedReason: "Enable automatic updates for managed tools") else { throw InstallError.message("Authentication failed.") }
        }
        guard !busy, expected == preferences.revision else { throw InstallError.message("Update state changed during authentication.") }
        try store.write(JSONEncoder().encode(next), account: "preferences")
        preferences = next
    }
    func update(candidate: String, replacing: String, tool: String = "gh", allowRunning: Bool? = nil, foreground: Bool = true, requester: ExecutionEvidence? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        if let startupError { throw startupError }
        guard !busy, Catalog.validDigest(candidate) else { throw InstallError.message("Update busy or candidate changed.") }
        busy = true; defer { busy = false }
        let name = tool == "aws" ? "awscli" : tool
        let installed = try await installer.state(tool: tool)
        guard installed.candidate.digest == candidate, installed.updateAvailable, installed.installed?.digest == replacing, let directory = installed.installedDirectory else {
            throw InstallError.message("The installed package changed. Refresh before retrying.")
        }
        var approved = allowRunning == true
        if !approved, try InstallationStore.hasRunningProcesses(in: URL(fileURLWithPath: directory)) {
            guard allowRunning == nil else { throw InstallError.message(name + " is running. Retry with bru upgrade --allow-running.") }
            let window = ApprovalConfirmation(
                title: "Upgrade " + name + " while it is running?",
                details: "Restart the running process after upgrading to use the new version.",
                confirm: "Upgrade Anyway", defaultToCancel: true,
                context: ApprovalLayout.packageRequester(requester, width: ApprovalLayout.compactWidth) ?? ApprovalLayout.section("Unverified requester")
            )
            guard try await PackageReview.present(window, willPresent: {}) == .alertFirstButtonReturn else { throw InstallError.canceled }
            approved = true
        }
        return try await publish(reviewed: installed.candidate, replacing: replacing, tool: tool, allowRunning: approved, foreground: foreground, progress: progress)
    }
    private func publish(reviewed: Catalog, replacing: String, tool: String = "gh", allowRunning: Bool = false, foreground: Bool = true, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        defer { PackageSnapshotCache.shared.changed() }
        return try await withCheckedThrowingContinuation { continuation in
            installer.perform(tool == "gh" ? "update" : tool + "-update", reviewed: reviewed, replacing: replacing, allowRunning: allowRunning, foreground: foreground, progress: progress) { result, failure in
                if let result { continuation.resume(returning: result) }
                else { continuation.resume(throwing: InstallError.message(failure ?? "Update failed.")) }
            }
        }
    }
    private func automaticUpdate() async {
        for tool in ["gh", "aws"] { await automaticUpdate(tool: tool) }
    }
    private func automaticUpdate(tool: String) async {
        guard startupError == nil, !busy, (tool == "aws" ? preferences.awsAutomatic : preferences.ghAutomatic) else { return }
        let revision = preferences.revision
        do {
            let state = try await installer.state(tool: tool, installedOnly: true)
            guard !busy, preferences.revision == revision, (tool == "aws" ? preferences.awsAutomatic : preferences.ghAutomatic),
                  state.automaticEligible, let installed = state.installed else { return }
            busy = true; defer { busy = false }
            _ = try await publish(reviewed: state.candidate, replacing: installed.digest, tool: tool, foreground: false)
        } catch {
            // Running-tool deferral and transient service failures retry quietly.
            // Explicit discovery remains available and reports its own errors.
        }
    }
}
