import Foundation
import IrnBruCore

@_cdecl("bru_initial_major")
public func bruInitialMajor(_ installed: UnsafePointer<CChar>, _ candidate: UnsafePointer<CChar>) -> Int64 {
    MajorUpgradePolicy.initialMajor(installed: String(cString: installed), candidate: String(cString: candidate)).map(Int64.init) ?? -1
}

@_cdecl("bru_major_upgrade_deadline")
public func bruMajorUpgradeDeadline(_ package: UnsafePointer<CChar>, _ major: Int64, _ timestamp: UnsafePointer<CChar>) -> Double {
    let date = try? Date(String(cString: timestamp), strategy: .iso8601)
    return MajorUpgradePolicy.deadline(package: String(cString: package), major: Int(major), catalogDate: date).timeIntervalSince1970
}

@_cdecl("bru_defer_major_upgrades")
public func bruDeferMajorUpgrades() -> Bool { MajorUpgradePolicy.enabled }
