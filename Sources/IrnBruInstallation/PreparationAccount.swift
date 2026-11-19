import Foundation
import Darwin
import OpenDirectory

// Only the privileged publisher provisions this fixed, non-login identity.
enum PreparationAccount {
    static let name = "_irnbru_prepare"
    static let localAuthenticationAuthority = "dsAttrTypeNative:authentication_authority"
    typealias Attributes = [String: [String]]
    struct Plan {
        let id: String
        let createUser: Bool
        let createGroup: Bool
    }
    static func userAttributes(_ id: String) -> Attributes {
        [kODAttributeTypeUniqueID: [id], kODAttributeTypePrimaryGroupID: [id],
         kODAttributeTypeNFSHomeDirectory: ["/var/empty"], kODAttributeTypeUserShell: ["/usr/bin/false"],
         kODAttributeTypeFullName: ["IrnBru Isolated Preparation"],
         "dsAttrTypeNative:IsHidden": ["1"], kODAttributeTypePassword: ["*"],
         kODAttributeTypeAuthenticationAuthority: [";DisabledUser;"]]
    }
    static func groupAttributes(_ id: String) -> Attributes {
        [kODAttributeTypePrimaryGroupID: [id], kODAttributeTypeFullName: ["IrnBru Isolated Preparation"]]
    }
    static func plan(users: [Attributes], groups: [Attributes]) throws -> Plan {
        let matches = users.filter { ($0[kODAttributeTypeRecordName] ?? []).contains(name) }
        let groupMatches = groups.filter { ($0[kODAttributeTypeRecordName] ?? []).contains(name) }
        guard matches.count <= 1, groupMatches.count <= 1 else { throw conflict() }
        let user = matches.first, group = groupMatches.first
        let used = Set((users + groups).flatMap { ($0[kODAttributeTypeUniqueID] ?? []) + ($0[kODAttributeTypePrimaryGroupID] ?? []) })
        guard let id = user?[kODAttributeTypeUniqueID]?.first ?? group?[kODAttributeTypePrimaryGroupID]?.first ?? (450..<500).map(String.init).first(where: { !used.contains($0) }),
              let number = UInt32(id), number > 0, number < 500 else { throw conflict() }
        if let user {
            // The local record exposes the disabled authority even when Open Directory omits the standard attribute.
            for (key, value) in userAttributes(id) where key != kODAttributeTypePassword {
                let storedKey = key == kODAttributeTypeAuthenticationAuthority ? localAuthenticationAuthority : key
                // Open Directory can keep the short name as the display name during creation.
                if key == kODAttributeTypeFullName, user[key] == [name], group?[key] == value { continue }
                guard user[storedKey] == value else { throw conflict() }
            }
            guard user[kODAttributeTypeRecordName] == [name] else { throw conflict() }
        }
        if let group {
            for (key, value) in groupAttributes(id) {
                // The former setup script omitted the group's display name.
                if key == kODAttributeTypeFullName && group[key] == nil && user != nil { continue }
                guard group[key] == value else { throw conflict() }
            }
            guard group[kODAttributeTypeRecordName] == [name],
                  [kODAttributeTypeGroupMembership, kODAttributeTypeGroupMembers, kODAttributeTypeNestedGroups].allSatisfy({ (group[$0] ?? []).isEmpty }) else { throw conflict() }
        }
        for other in users where !(other[kODAttributeTypeRecordName] ?? []).contains(name) {
            guard !(other[kODAttributeTypeUniqueID] ?? []).contains(id), !(other[kODAttributeTypePrimaryGroupID] ?? []).contains(id) else { throw conflict() }
        }
        for other in groups where !(other[kODAttributeTypeRecordName] ?? []).contains(name) {
            guard !(other[kODAttributeTypePrimaryGroupID] ?? []).contains(id),
                  !(other[kODAttributeTypeGroupMembership] ?? []).contains(name),
                  Set(other[kODAttributeTypeGroupMembers] ?? []).isDisjoint(with: user?[kODAttributeTypeGUID] ?? []) else { throw conflict() }
        }
        return Plan(id: id, createUser: user == nil, createGroup: group == nil)
    }
    static func ensure() throws {
        guard geteuid() == 0 else { throw InstallError.message("Preparation setup requires the privileged helper.") }
        let node = try ODNode(session: ODSession.default(), name: "/Local/Default")
        let attributes = Array(Set(userAttributes("450").keys).union(groupAttributes("450").keys)
            .union([kODAttributeTypeRecordName, kODAttributeTypeGUID, kODAttributeTypeGroupMembership, kODAttributeTypeGroupMembers, kODAttributeTypeNestedGroups, localAuthenticationAuthority]))
        func records(_ type: String) throws -> [Attributes] {
            let query = try ODQuery(node: node, forRecordTypes: type, attribute: kODAttributeTypeRecordName,
                                    matchType: ODMatchType(kODMatchAny), queryValues: nil,
                                    returnAttributes: attributes, maximumResults: 0)
            guard let records = try query.resultsAllowingPartial(false) as? [ODRecord] else { throw conflict() }
            return try records.map { record in
                let details = try record.recordDetails(forAttributes: attributes)
                return details.reduce(into: Attributes()) { result, entry in
                    if let key = entry.key as? String, let strings = entry.value as? [String] { result[key] = strings }
                }
            }
        }
        let next = try plan(users: records(kODRecordTypeUsers), groups: records(kODRecordTypeGroups))
        // Complete records make interrupted setup retryable without repairing unrelated accounts.
        if next.createGroup { _ = try node.createRecord(withRecordType: kODRecordTypeGroups, name: name, attributes: groupAttributes(next.id)) }
        if next.createUser { _ = try node.createRecord(withRecordType: kODRecordTypeUsers, name: name, attributes: userAttributes(next.id)) }
        let verified = try plan(users: records(kODRecordTypeUsers), groups: records(kODRecordTypeGroups))
        guard !verified.createUser, !verified.createGroup else { throw conflict() }
    }
    private static func conflict() -> InstallError {
        .message("Cannot set up the isolated preparation account: an existing account or group conflicts with its security settings.")
    }
}

extension InstallationStore {
    public func ensurePreparationAccount() throws {
        try locked { try PreparationAccount.ensure() }
    }
}
