import Foundation

public enum MajorUpgradePolicy {
    private static let domain = "dev.mxcl.irnbru"
    private static let setting = "deferMajorUpgrades"
    // macOS treats the bundled bru executable as part of the main app's defaults domain.
    private static var preferences: UserDefaults {
        if Bundle.main.bundleIdentifier == domain { return .standard }
        return UserDefaults(suiteName: domain) ?? .standard
    }

    public static var enabled: Bool {
        get { preferences.object(forKey: setting) as? Bool ?? true }
        set { preferences.set(newValue, forKey: setting) }
    }

    // A packaging revision (2.0.0_1) is not an upstream patch.
    public static func initialMajor(installed: String, candidate: String) -> Int? {
        func components(_ version: String) -> [Int]? {
            guard let match = version.wholeMatch(of: #/v?([0-9]+(?:\.[0-9]+)*)(?:_[0-9]+)?/#) else { return nil }
            let parts = match.1.split(separator: ".")
            let numbers = parts.compactMap { Int($0) }
            return numbers.count == parts.count ? numbers : nil
        }
        guard let old = components(installed)?.first, let new = components(candidate),
              let major = new.first, major > old, new.dropFirst().allSatisfy({ $0 == 0 }) else { return nil }
        return major
    }

    public static func deadline(package: String, major: Int, catalogDate: Date?, now: Date = .now,
                                defaults: UserDefaults? = nil) -> Date {
        let store = defaults ?? preferences
        let key = "majorUpgradeFirstSeen.\(package).\(major)"
        let previous = store.object(forKey: key) as? Date
        let earliest = min(previous ?? now, catalogDate ?? now, now)
        if previous != earliest { store.set(earliest, forKey: key) }
        return earliest.addingTimeInterval(14 * 24 * 60 * 60)
    }
}
