import AppKit
import Foundation
import IrnBruCore
import Testing
@testable import IrnBruHelper

// A real, uniquely named launchd job. Its registration lives under a temporary
// home and its stand-in executable never touches the package prefix.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_LAUNCHD"] == "1"))
func formulaServiceSessionAndRegistration() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let executable = home.appending(path: "fixture")
    try Data("#!/bin/sh\nexec /bin/sleep 120\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    let manager = FormulaServices(home: home, executable: executable.path)
    let name = "fixture-" + UUID().uuidString.lowercased()
    let definition = #"{"arguments":["bin/fixture"],"keep_alive":true,"prefix_workdir":true}"#
    let pkg = FormulaServices.Package(name: name, path: "/opt/bru/pkg/" + name + "/1", service: definition, serviceGeneration: String(repeating: "a", count: 64))
    func row() async throws -> IrnBruCore.FormulaServiceRow {
        let rows = try await manager.rows([pkg])
        return try #require(rows.first { $0.name == name })
    }
    let initial = try await row()
    #expect(initial.eligible && !initial.loaded && !initial.registered)
    do {
        try await manager.change(.run, name: name, package: pkg)
        var running = try await row()
        for _ in 0..<50 where running.pid == nil {
            try await Task.sleep(for: .milliseconds(100))
            running = try await row()
        }
        #expect(running.pid != nil && !running.registered)
        let other = FormulaServices.Package(name: name + "@2", path: pkg.path, service: definition, serviceGeneration: pkg.serviceGeneration)
        let inventory = try await manager.rows([pkg, other]).filter { $0.name.hasPrefix(name) }
        #expect(inventory.map(\.name) == [name, other.name])
        #expect(inventory.map(\.status) == ["Running", "Stopped"])
        try await manager.change(.start, name: name, package: pkg)
        let promoted = try await row()
        #expect(promoted.registered && promoted.pid == running.pid)
        try await manager.change(.restart, name: name, package: pkg)
        let stale = try await manager.rows([]).first { $0.name == name }
        #expect(stale?.registered == true && stale?.eligible == false)
        try await manager.change(.stop, name: name, package: nil)
        try await manager.change(.stop, name: name, package: pkg)
        let stopped = try await row()
        #expect(stopped.eligible && !stopped.registered && !stopped.loaded)
    } catch {
        try? await manager.change(.stop, name: name, package: pkg)
        throw error
    }
}

@Test func serviceStatusDescribesTheCurrentProcessAndLastExit() {
    func status(loaded: Bool = true, pid: Int? = nil, exit: Int?) -> String {
        FormulaServiceRow(name: "piknik", registered: true, loaded: loaded, pid: pid,
                          exitCode: exit, eligible: true, issue: nil).status
    }
    #expect(status(exit: 1) == "Failed (exit code 1)")
    #expect(status(exit: -15) == "Terminated by signal 15")
    #expect(status(pid: 123, exit: 1) == "Running")
    #expect(status(exit: 0) == "Waiting")
    #expect(status(loaded: false, exit: nil) == "Stopped")
}

@Test @MainActor func serviceReviewDistinguishesCancellationFromInterruption() throws {
    try PackageReview.checkResponse(.alertFirstButtonReturn, isCurrent: true, kind: .service)
    for (response, current, message) in [
        (NSApplication.ModalResponse.alertSecondButtonReturn, true, "Service change canceled."),
        (.abort, true, "Service review interrupted."),
        (.alertSecondButtonReturn, false, "Service requester disconnected or approval settings changed."),
    ] {
        do {
            try PackageReview.checkResponse(response, isCurrent: current, kind: .service)
            Issue.record("Unexpected service approval")
        } catch {
            #expect(error.localizedDescription == message)
        }
    }
}
