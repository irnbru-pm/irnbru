import SwiftUI
import IrnBruCore

@MainActor @Observable final class ServicesModel {
    typealias Peer = (@escaping @Sendable (Error) -> Void) -> EngineService?
    let peer: Peer
    var visible = false
    var rows: [FormulaServiceRow] = []
    var available = false
    var busy = false
    var inventoryError: String?
    var actionError: String?
    private var request: UUID?

    init(peer: @escaping Peer) { self.peer = peer }

    func refresh() {
        guard visible, request == nil, !busy else { return }
        let id = UUID()
        request = id
        let receive: @Sendable (Data?, String?) -> Void = { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.request = nil
                do {
                    guard let data else { throw NSError(domain: "IrnBru", code: 1, userInfo: [NSLocalizedDescriptionKey: error ?? "Helper unavailable."]) }
                    self.rows = try JSONDecoder().decode([FormulaServiceRow].self, from: data)
                    self.available = true
                    self.inventoryError = nil
                } catch { self.invalidate(error.localizedDescription) }
            }
        }
        guard let helper = peer({ receive(nil, $0.localizedDescription) }) else {
            invalidate("Open General to reconnect to the helper."); return
        }
        helper.formulaServices(reply: receive)
    }

    func invalidate(_ message: String) {
        request = nil
        available = false
        inventoryError = message
    }

    func perform(_ action: FormulaServiceAction, row: FormulaServiceRow) {
        guard available, !busy, row.allows(action) else { return }
        request = nil
        actionError = nil
        busy = true
        let finish: @Sendable (String?, String?) -> Void = { [weak self] _, error in
            Task { @MainActor in
                guard let self else { return }
                self.actionError = error
                self.busy = false
                self.refresh()
            }
        }
        guard let helper = peer({ finish(nil, $0.localizedDescription) }) else {
            busy = false
            invalidate("Open General to reconnect to the helper."); return
        }
        helper.changeFormulaService(row.name, action: action.rawValue, reply: finish)
    }
}

struct FormulaServicesView: View {
    let model: ServicesModel
    @State private var selection: String?
    private var selected: FormulaServiceRow? { model.rows.first { $0.name == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Table(model.rows, selection: $selection) {
                TableColumn("Formula", value: \.name)
                TableColumn("Status", value: \.status)
                TableColumn("Starts at Login") { Text($0.registered ? "Yes" : "No") }
            }
            .overlay {
                if let error = model.inventoryError {
                    ContentUnavailableView("Service inventory unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if !model.available { ProgressView() }
                else if model.rows.isEmpty {
                    ContentUnavailableView("No eligible services", systemImage: "gearshape.2", description: Text("Install a formula with a supported service to manage it here."))
                }
            }
            Divider()
            if let message = model.actionError ?? selected?.issue {
                Text(message).foregroundStyle(.secondary).textSelection(.enabled).padding([.horizontal, .top])
            }
            HStack {
                ForEach(FormulaServiceAction.allCases, id: \.self) { action in
                    Button(action.title) { if let selected { model.perform(action, row: selected) } }
                        .disabled(!model.available || model.busy || selected?.allows(action) != true)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
            }.padding()
        }
        .task(id: model.visible) {
            guard model.visible else { return }
            while !Task.isCancelled {
                model.refresh()
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
    }
}
