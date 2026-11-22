import SwiftUI

struct GitHubCredentialsView: View, Equatable {
    struct Entry: Equatable {
        let account: String
        let saved: String
        let age: String?
        let returns: Int?
    }

    var entries: [Entry] = []
    var trackingSince: Date?
    var status = "GitHub credentials unavailable"

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                details
                Spacer(minLength: 0)
                login
            }
            VStack(alignment: .leading, spacing: 16) {
                details
                login
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var login: some View {
        TerminalSnippet(command: "gh auth login").fixedSize()
    }

    private var exfiltrationHelp: String {
        let description = "Tokens returned to gh auth token on this Mac"
        guard let trackingSince else { return description + "." }
        return description + " since " + trackingSince.formatted(date: .abbreviated, time: .omitted) + "."
    }

    @ViewBuilder private var details: some View {
        if entries.isEmpty {
            Text(status).foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow {
                    Text("Account")
                    Text("First saved")
                    Text("Secret Exfiltrations")
                        .gridColumnAlignment(.trailing)
                        .help(exfiltrationHelp)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                ForEach(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    GridRow(alignment: .firstTextBaseline) {
                        Text(entry.account).fontWeight(.semibold).textSelection(.enabled)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.saved)
                            if let age = entry.age {
                                Text(age).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(entry.returns.map { $0.formatted() } ?? "—")
                            .monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(entry.account), first saved \(entry.saved), \(entry.age ?? ""), secret exfiltrations \(entry.returns.map(String.init) ?? "unavailable")")
                }
            }
        }
    }
}
