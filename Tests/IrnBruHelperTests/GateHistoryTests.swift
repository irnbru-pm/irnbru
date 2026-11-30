import IrnBruAuthorization
@testable import IrnBruHelper
import Testing

@Test func gateHistorySharesItsLimitAcrossGatesAndReturnsNewestFirst() {
    var history = GateHistory()
    let events = (0..<60).map { index in
        GateEvent(gate: index.isMultiple(of: 2) ? "az" : "gh", outcome: .allowed,
                  operation: "Read Only", launcher: "Terminal", details: String(index))
    }
    for event in events { history.record(event) }
    for gate in ["az", "gh"] {
        #expect(history.events(for: gate) == events.suffix(50).reversed().filter { $0.gate == gate })
        #expect(GateHistory().events(for: gate).isEmpty)
    }
}
