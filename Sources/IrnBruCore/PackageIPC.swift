import Foundation

public enum PackageIdentity {
    public static let service = "dev.mxcl.irnbru.packages"
    public static let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.bru\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
}

// The CLI cannot use the app's policy, credential, or approval-management methods.
@objc public protocol PackageService {
    func planPackages(_ arguments: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    func managedPackageState(_ tool: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func upgradeManagedPackage(_ tool: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    func formulaServices(reply: @escaping @Sendable (Data?, String?) -> Void)
    func changeFormulaService(_ name: String, action: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func bottleInventory(reply: @escaping @Sendable (Data?, String?) -> Void)
    func installBottle(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func uninstallPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func cleanupPackages(_ names: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func upgradeBatch(_ request: Data, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)
    func upgradeBottle(_ name: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void)

    func packageInstallationState(_ package: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func installPackage(_ package: String, candidate: String, reply: @escaping @Sendable (String?, String?) -> Void)
}

// Informational only: the CLI cannot turn progress into approval authority.
@objc public protocol PackageProgress {
    func installationProgress(_ message: String)
    func preparationStarted()
    func humanApprovalRequired()
}
