import Foundation
import IrnBruCore
import Testing

private func requiredMethods(_ interface: Protocol) throws -> Set<String> {
    var count: UInt32 = 0
    let methods = try #require(protocol_copyMethodDescriptionList(interface, true, true, &count))
    defer { free(methods) }
    return Set(UnsafeBufferPointer(start: methods, count: Int(count)).compactMap { $0.name.map(NSStringFromSelector) })
}

@Test func managementInterfaceIsLifecycleOnly() throws {
    let lifecycle = try requiredMethods(InstallerLifecycleService.self)
    let packages = try requiredMethods(InstallationService.self)
    #expect(lifecycle == Set([
        #selector(InstallerLifecycleService.generation(reply:)),
        #selector(InstallerLifecycleService.trashHomebrew(expectedInode:reply:)),
        #selector(InstallerLifecycleService.refreshCLI(expectedGeneration:reply:)),
        #selector(InstallerLifecycleService.releaseIdle(reply:)),
        #selector(InstallerLifecycleService.waitForIdle(retiring:reply:))
    ].map(NSStringFromSelector)))
    #expect(lifecycle.isDisjoint(with: packages))
    // Keep the operation inventory in Docs/Planning/privileged-installer-review.md current.
    #expect(packages.count == 25)
}
