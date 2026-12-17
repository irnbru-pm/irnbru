import Foundation

public enum ApprovalWindowFocus: String, CaseIterable, Sendable {
    case never, activeApp, always
}

public enum ApprovalShortcut: String, CaseIterable, Sendable {
    case none, enter, commandEnter
}

package struct FocusAssociation: Codable, Hashable, Sendable {
    package let appName: String
    package let appKey: String
    package let helperName: String
    package let helperKey: String

    package init(appName: String, appKey: String, helperName: String, helperKey: String) {
        self.appName = appName
        self.appKey = appKey
        self.helperName = helperName
        self.helperKey = helperKey
    }
}

public enum AppPreferences {
    package static var useGitHubCLI: Bool {
        get { defaults.object(forKey: "useGitHubCLI") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "useGitHubCLI") }
    }

    public static var approvalShortcut: ApprovalShortcut {
        get { defaults.string(forKey: "approvalShortcut").flatMap(ApprovalShortcut.init(rawValue:)) ?? .enter }
        set { defaults.set(newValue.rawValue, forKey: "approvalShortcut") }
    }

    package static var focusAssociations: [FocusAssociation] {
        get {
            guard let data = defaults.data(forKey: "focusAssociations") else { return [] }
            return (try? JSONDecoder().decode([FocusAssociation].self, from: data)) ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "focusAssociations") }
    }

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

    public static var varyApprovalSoundByFocus: Bool {
        get { defaults.object(forKey: "varyApprovalSoundByFocus") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "varyApprovalSoundByFocus") }
    }

    private static let approvalSoundKey = "playApprovalSound"

    public static var playApprovalSound: Bool {
        get { defaults.object(forKey: approvalSoundKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: approvalSoundKey) }
    }
}
