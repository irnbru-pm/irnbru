import SwiftUI

struct OnboardingTour: View {
    enum Feature: String, CaseIterable {
        case packages = "Packages", credentials = "Credentials", agents = "Agents"

        var label: String {
            switch self {
            case .packages: "Package installs"
            case .credentials: "Credentials"
            case .agents: "Agent approvals"
            }
        }

        var symbol: String {
            switch self {
            case .packages: "shippingbox"
            case .credentials: "key"
            case .agents: "checkmark.shield"
            }
        }

        var title: String {
            switch self {
            case .packages: "A click can’t approve this install"
            case .credentials: "Keep your token out of agent logs"
            case .agents: "Allow reads. Review deletes."
            }
        }

        var detail: LocalizedStringKey {
            switch self {
            case .packages: "An agent with Computer Use can click an Install button. With Touch ID enabled, ChatGPT needs your fingerprint to install `jq`."
            case .credentials: "If an agent runs `gh auth token`, your token could end up in its logs. IrnBru asks before letting GitHub CLI print it."
            case .agents: "Let ChatGPT list files in S3 but ask before deleting them. With **Blessed Scripts**, you can preapprove a cleanup script for that agent. If the script changes, you review it again."
            }
        }

        var screenshot: NSImage {
            NSImage(contentsOf: Bundle.module.url(forResource: rawValue, withExtension: "png", subdirectory: "Tour")!)!
        }
    }

    @State private var selected = Feature.packages
    private let backdrop = NSImage(contentsOf: Bundle.module.url(forResource: "Backdrop", withExtension: "jpg", subdirectory: "Tour")!)!

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Meet IrnBru").font(.system(size: 28, weight: .bold))
                Text("Homebrew, rebuilt for agents.").font(.title3).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 24)
                ForEach(Feature.allCases, id: \.self) { feature in
                    Button {
                        selected = feature
                    } label: {
                        Label(feature.label, systemImage: feature.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .foregroundStyle(feature == selected ? Color.white : Color.primary)
                            .background(feature == selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(feature == selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 54)
            .frame(width: 236)
            .frame(maxHeight: .infinity, alignment: .top)

            VStack(alignment: .leading, spacing: 0) {
                Image(nsImage: selected.screenshot)
                    .resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { Image(nsImage: backdrop).resizable().scaledToFill() }
                    .clipped()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(selected.title).font(.system(size: 24, weight: .bold))
                    Text(selected.detail).font(.system(size: 15)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 124)
            }
        }
    }
}
