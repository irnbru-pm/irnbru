import Foundation
import Testing
@testable import IrnBruAuthorization

// Optional offline audit against a GitHub OpenAPI snapshot. Keep exceptions by
// operation ID so an overly broad path rule fails even when the totals match.
private let descriptionPath = ProcessInfo.processInfo.environment["IRNBRU_GITHUB_OPENAPI"]

@Test(.enabled(if: descriptionPath != nil))
func githubRESTParityWithAutomicVault() throws {
    struct Operation: Decodable { let operationId: String }
    struct Description: Decodable { let paths: [String: [String: Operation]] }
    let file = URL(fileURLWithPath: try #require(descriptionPath))
    let api = try JSONDecoder().decode(Description.self, from: Data(contentsOf: file))
    let review: Set<String> = [
        "migrations/download-archive-for-org", "migrations/get-archive-for-authenticated-user",
        "actions/download-artifact",
    ]
    let logs: Set<String> = [
        "actions/download-job-logs-for-workflow-run",
        "actions/download-step-logs-for-workflow-run-job", "actions/download-workflow-run-attempt-logs",
        "actions/download-workflow-run-logs",
    ]
    let disclosures: Set<String> = [
        "apps/create-from-manifest", "apps/create-installation-access-token",
        "apps/check-token", "apps/reset-token", "apps/scope-token",
        "actions/generate-runner-jitconfig-for-org", "actions/generate-runner-jitconfig-for-repo",
        "actions/create-registration-token-for-org", "actions/create-registration-token-for-repo",
        "actions/create-remove-token-for-org", "actions/create-remove-token-for-repo",
        "secret-scanning/list-alerts-for-org", "secret-scanning/list-alerts-for-repo",
        "secret-scanning/get-alert", "secret-scanning/update-alert", "secret-scanning/list-locations-for-alert",
    ]
    var count = 0
    for (route, methods) in api.paths {
        let endpoint = route.replacing(/\{[^}]+\}/, with: "123")
        for (method, operation) in methods {
            let expected: SecretGateRequestClassification
            if review.contains(operation.operationId) || logs.contains(operation.operationId) {
                expected = .unknown
            } else if disclosures.contains(operation.operationId) || route.contains("/copilot/metrics/reports/") {
                expected = .secretDump
            } else {
                expected = method == "get" ? .readOnly : .mutating
            }
            let args = ["api", "--method", method.uppercased(), endpoint, "--include"]
            #expect(ghRequestClassification(args) == expected, "\(operation.operationId)")
            let redacted: SecretGateRequestClassification = logs.contains(operation.operationId) ? .readOnly : expected
            #expect(ghRequestClassification(args, redactsRedirects: true) == redacted, "\(operation.operationId)")
            count += 1
        }
    }
    #expect(count == 1301)
}
