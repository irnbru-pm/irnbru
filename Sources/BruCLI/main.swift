import Foundation
import AV5Core
import AV5Installation

let usage = "Usage: bru status [jq|gh] | bru install <jq|gh>\nPackages: jq (Homebrew core), gh (Automic Vault Isotope).\nInstallation is reviewed in IrnBru. Updates and removal use the app's supported controls."
let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args == ["--help"] || args == ["-h"] { print(usage); exit(0) }
guard getuid() != 0, geteuid() == getuid() else { fputs("bru: run as your normal user, without sudo.\n", stderr); exit(1) }
guard let operation = args.first, ["status", "install"].contains(operation),
      (operation == "status" && args.count == 1) || (args.count == 2 && ManagedPackage(rawValue: args[1]) != nil) else {
    fputs("\(usage)\n", stderr); exit(64)
}
let packages = args.count == 2 ? [ManagedPackage(rawValue: args[1])!] : ManagedPackage.allCases
let connection = NSXPCConnection(machServiceName: PackageIdentity.service)
connection.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
connection.remoteObjectInterface = NSXPCInterface(with: PackageService.self)
connection.activate()
defer { connection.invalidate() }
@Sendable func fail(_ message: String) -> Never { fputs("bru: \(message)\n", stderr); exit(1) }
// Synchronous XPC is confined to this command-line process, never the app's main thread.
guard let peer = connection.synchronousRemoteObjectProxyWithErrorHandler({ _ in fail("Package service unavailable. Open the current IrnBru app.") }) as? PackageService else { fail("Invalid package service.") }
for package in packages {
    if operation == "status" {
        peer.packageInstallationState(package.rawValue) { data, error in
            guard let data, data.count <= 8192, let state = try? JSONDecoder().decode(InstallationState.self, from: data), state.candidate == package.candidate else { fail(error ?? "Update IrnBru; package catalog mismatch.") }
            print("\(package.rawValue)\t\(state.installed.map { "installed \($0.version)" } ?? "not installed")\t\(package.command)")
        }
    } else {
        print("Review installation in IrnBru…")
        peer.installPackage(package.rawValue, candidate: package.candidate.digest) { result, error in
            guard let result else { fail(error ?? "Installation failed.") }
            print(result)
        }
    }
}
