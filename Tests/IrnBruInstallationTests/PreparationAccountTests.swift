import Testing
import OpenDirectory
@testable import IrnBruInstallation

private func accountRecords(_ id: String = "450") -> (PreparationAccount.Attributes, PreparationAccount.Attributes) {
    var user = PreparationAccount.userAttributes(id), group = PreparationAccount.groupAttributes(id)
    user[kODAttributeTypeRecordName] = [PreparationAccount.name]
    user[PreparationAccount.localAuthenticationAuthority] = user.removeValue(forKey: kODAttributeTypeAuthenticationAuthority)
    group[kODAttributeTypeRecordName] = [PreparationAccount.name]
    return (user, group)
}
@Test func preparationAccountSelectsUnusedIdentityAndReusesValidatedRecords() throws {
    let other: PreparationAccount.Attributes = [kODAttributeTypeRecordName: ["other"], kODAttributeTypeUniqueID: ["450"], kODAttributeTypePrimaryGroupID: ["451"]]
    let new = try PreparationAccount.plan(users: [other], groups: [])
    #expect(new.id == "452" && new.createUser && new.createGroup)
    let (user, group) = accountRecords()
    let existing = try PreparationAccount.plan(users: [user], groups: [group])
    #expect(existing.id == "450" && !existing.createUser && !existing.createGroup)
    var legacyGroup = group; legacyGroup[kODAttributeTypeFullName] = nil
    #expect(try !PreparationAccount.plan(users: [user], groups: [legacyGroup]).createGroup)
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [], groups: [legacyGroup]) }
    let interrupted = try PreparationAccount.plan(users: [], groups: [group])
    #expect(interrupted.id == "450" && interrupted.createUser && !interrupted.createGroup)
    let missingGroup = try PreparationAccount.plan(users: [user], groups: [])
    #expect(missingGroup.id == "450" && !missingGroup.createUser && missingGroup.createGroup)
}
@Test func preparationAccountRejectsConflictsWithoutChangingThem() throws {
    let (user, group) = accountRecords()
    for (key, value) in [(kODAttributeTypeUniqueID, "0"), (kODAttributeTypeNFSHomeDirectory, "/Users/someone"), (kODAttributeTypeUserShell, "/bin/zsh"), (PreparationAccount.localAuthenticationAuthority, ";ShadowHash;"), (kODAttributeTypePrimaryGroupID, "20"), ("dsAttrTypeNative:IsHidden", "0")] {
        var changed = user; changed[key] = [value]
        #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [changed], groups: [group]) }
    }
    var foreignGroup = group; foreignGroup[kODAttributeTypeFullName] = ["Another service"]
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [], groups: [foreignGroup]) }
    var members = group; members[kODAttributeTypeGroupMembership] = ["someone"]
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [user], groups: [members]) }
    let collision: PreparationAccount.Attributes = [kODAttributeTypeRecordName: ["another"], kODAttributeTypeUniqueID: ["450"]]
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [user, collision], groups: [group]) }
    let occupied = (450..<500).map { [kODAttributeTypeRecordName: ["user\($0)"], kODAttributeTypeUniqueID: [String($0)]] }
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: occupied, groups: []) }
}

@Test func preparationAccountAcceptsOpenDirectoryDefaultDisplayNameWithDisabledAuthentication() throws {
    var (user, group) = accountRecords()
    user[kODAttributeTypeFullName] = [PreparationAccount.name]
    let existing = try PreparationAccount.plan(users: [user], groups: [group])
    #expect(existing.id == "450" && !existing.createUser && !existing.createGroup)
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [user], groups: []) }
    var foreignGroup = group
    foreignGroup[kODAttributeTypeGroupMembership] = ["someone"]
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [user], groups: [foreignGroup]) }
    user[PreparationAccount.localAuthenticationAuthority] = nil
    #expect(throws: (any Error).self) { try PreparationAccount.plan(users: [user], groups: [group]) }
}
