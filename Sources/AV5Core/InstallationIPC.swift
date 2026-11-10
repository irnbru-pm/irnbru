import Foundation

public enum InstallationIdentity {
    public static let service = "com.automicvault.av5.irnbru-installer"
    public static let command = "/opt/irnbru/bin/gh"
    public static let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"com.automicvault.av5.installer\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
}

@objc public protocol InstallationService {
    func jqInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func installJQ(candidate: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func awsInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func publishAWS(digest: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func installationState(reply: @escaping @Sendable (Data?, String?) -> Void)
    func updateGH(_ payload: Data, digest: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func status(reply: @escaping @Sendable (String?, String?) -> Void)
    func installGH(_ payload: Data, digest: String, reply: @escaping @Sendable (String?, String?) -> Void)
    func removeGH(digest: String, reply: @escaping @Sendable (String?, String?) -> Void)
}
