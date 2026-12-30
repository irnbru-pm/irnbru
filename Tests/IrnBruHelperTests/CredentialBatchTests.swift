import Testing
import IrnBruCore
import IrnBruAuthorization
@testable import IrnBruHelper

@MainActor @Test(arguments: [true, false])
func credentialBatchRequestsOneApproval(expire: Bool) async throws {
    let plans = ["first", "second", "third"].map {
        Session.MigrationPlan(package: .gh, sso: nil, reviewedProject: nil, description: $0)
    }
    var approvals = 0
    var imported: [String] = []
    let results = try await Session.runMigration(plans, current: { !expire || imported.isEmpty }, approve: {
        approvals += 1
        return true
    }, perform: { plan in
        imported.append(plan.description)
        return .init(.kept)
    })
    #expect(approvals == 1)
    #expect(imported == (expire ? ["first"] : ["first", "second", "third"]))
    #expect(results.map(\.result) == (expire ? [.kept, .failed] : [.kept, .kept, .kept]))
}

@MainActor @Test func credentialBatchCancellationDoesNoWork() async {
    let plan = Session.MigrationPlan(package: .gh, sso: nil, reviewedProject: nil, description: "GitHub")
    do {
        _ = try await Session.runMigration([plan], current: { true }, approve: { false }, perform: { _ in
            Issue.record("Canceled import ran")
            return .init(.removed)
        })
        Issue.record("Canceled import succeeded")
    } catch {
        #expect(error.localizedDescription == "Import canceled.")
    }
}
