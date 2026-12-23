import Foundation

public enum InstallationIdentity {
    public static let service = "dev.mxcl.irnbru.bru-installer"
    public static let command = "/opt/bru/bin/gh"
    public static let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.installer\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
}

@objc public protocol InstallationService {
    func keepPackageListed(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func bottleInventory(reply: @escaping @Sendable (Data?, String?) -> Void)
    func prepareUninstall(_ names: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func prepareCleanup(_ names: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func prepareBottle(_ name: String, catalog: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    func prepareBatch(_ name: String, catalog: Data, upgrading: Bool, skipRunning: Bool, reply: @escaping @Sendable (Data?, String?) -> Void)
    func prepareBottleUpgrade(_ name: String, catalog: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    func approveBottleStep(_ job: String, digest: String, hooks: String, reply: @escaping @Sendable (Data?, String?) -> Void)

    func jqInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func installJQ(candidate: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func gcloudInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func cfInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func azInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)

    func doctlInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func vercelInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func firebaseInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func hogInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func supabaseInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func keyringInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func railwayInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)

    func flyInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func awsInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func publishBundle(_ archive: Data, package: String, review: Data, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    func publishAWS(_ payload: Data, digest: String, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    func installationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func updateGH(_ payload: Data, digest: String, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    func refreshBundledCLI(reply: @escaping @Sendable (String?, String?) -> Void)
    func status(reply: @escaping @Sendable (String?, String?) -> Void)
    func installGH(_ payload: Data, digest: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func removeGH(digest: String, reply: @escaping @Sendable (String?, String?) -> Void)
}

@objc public protocol InstallationProgress {
    func installationProgress(_ message: String)
}

// The management app gets only lifecycle operations. Package publication stays
// on the separate menu-helper interface.
@objc public protocol InstallerLifecycleService {
    func trashHomebrew(expectedInode: UInt64, reply: @escaping @Sendable (String?) -> Void)
    func refreshCLI(expectedGeneration: String, reply: @escaping @Sendable (String?) -> Void)
    func generation(reply: @escaping @Sendable (String) -> Void)
    func releaseIdle(reply: @escaping @Sendable () -> Void)
    func waitForIdle(retiring: Bool, reply: @escaping @Sendable (String?) -> Void)
}

extension InstallationIdentity {
    public static let lifecycle = service + ".lifecycle"
    public static let maintenance = service + ".maintenance"
    public static let generationKey = "IRNBRU_INSTALLER_GENERATION"
    public static let predecessor = "com.automicvault.av5.bru-installer"
}
