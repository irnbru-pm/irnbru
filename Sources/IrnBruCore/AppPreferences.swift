import Foundation

public enum ApprovalWindowFocus: String, CaseIterable, Sendable {
    case never, activeApp, always
}

public enum AppPreferences {
    // The helper and bundled CLI read preferences from the main app's domain.
    static var defaults: UserDefaults {
        if Bundle.main.bundleIdentifier == Identity.app { return .standard }
        return UserDefaults(suiteName: Identity.app) ?? .standard
    }

    public static var flashAutomaticApprovals: Bool {
        get { defaults.object(forKey: "flashAutomaticApprovals") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "flashAutomaticApprovals") }
    }

    public static var approvalWindowFocus: ApprovalWindowFocus {
        get { defaults.string(forKey: "approvalWindowFocus").flatMap(ApprovalWindowFocus.init(rawValue:)) ?? .activeApp }
        set { defaults.set(newValue.rawValue, forKey: "approvalWindowFocus") }
    }

    private static let approvalSoundKey = "playApprovalSound"

    public static var playApprovalSound: Bool {
        get { defaults.object(forKey: approvalSoundKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: approvalSoundKey) }
    }
}
