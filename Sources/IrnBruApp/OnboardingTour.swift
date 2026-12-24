import SwiftUI
import IrnBruAuthorization
import IrnBruInstallation

extension Paranoia {
    static func preset(at angle: Double) -> Self {
        angle < -30 ? .paranoid : angle > 30 ? .yolo : .sensible
    }

    var angle: Double {
        switch self {
        case .paranoid: -60
        case .sensible: 0
        case .yolo: 60
        }
    }

    var summary: String {
        switch self {
        case .yolo: "Let verified agents make changes, even deletions."
        case .sensible: "Let agents read. Ask before making changes."
        case .paranoid: "Ask me every time, even for reads and retries."
        }
    }

    var detail: String {
        switch self {
        case .yolo: "IrnBru still asks about unknown commands.\nMatching approvals last 10 minutes."
        case .sensible: "Verified agents can list resources. Changes need approval.\nIrnBru remembers matching approvals for 5 minutes."
        case .paranoid: "Listing resources, installing packages and deleting data all need approval.\nIrnBru starts with approval reuse off."
        }
    }

    var recommendation: String {
        switch self {
        case .yolo: "Start with hardened tools. Keep Homebrew for the rest."
        case .sensible: "Start with hardened tools and selected packages."
        case .paranoid: "Review everything IrnBru can migrate from Homebrew."
        }
    }

    func recommends(_ name: String) -> Bool {
        switch self {
        case .yolo: false
        case .sensible:
            ["git", "git-lfs", "node", "python", "go", "rust", "ruby", "jq", "npm", "pnpm", "yarn", "uv", "bun", "deno"]
                .contains(String(name.prefix { $0 != "@" }))
        case .paranoid: true
        }
    }
}

struct SetupChoices: Codable {
    var preset: Paranoia { settings.gatePreset }
    var touchID: Bool
    var settings: KeychainDefaults

    init(_ preset: Paranoia, touchID: Bool = true) {
        self.touchID = touchID
        settings = KeychainDefaults(syncEnabled: preset != .paranoid,
                                    accessibleAfterFirstUnlock: preset == .yolo,
                                    rememberApprovals: preset != .paranoid,
                                    approvalDuration: preset == .yolo ? .ten : .five, gatePreset: preset)
    }
}

@MainActor @Observable final class SetupModel {
    var step = OnboardingProgress.Step.welcome
    var choices = SetupChoices(.sensible)
    var touchIDAvailable = false
    var helperMessage = ""
    var shell: OnboardingShell.State = .fallback
    var busy = false
    var showingDetails = false
    var tools: [String] = []
    var excluded = Set<String>()
    var packageCount = 0
    var selectedPackages = 0

    func select(_ preset: Paranoia) {
        guard preset != choices.preset else { return }
        choices = SetupChoices(preset, touchID: choices.touchID)
        excluded.removeAll()
    }
}

private let amber = Color(red: 1, green: 0.51, blue: 0.04)

private extension ColorScheme {
    var accentInk: Color { self == .dark ? amber : Color(red: 0.75, green: 0.29, blue: 0.01) }
    var supportingInk: Color { self == .dark ? .secondary : Color(white: 0.39) }
    var tile: Color { self == .dark ? .white.opacity(0.065) : amber.opacity(0.13) }
}

private func artwork(_ name: String) -> Image {
    Image(nsImage: NSImage(contentsOf: Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "Tour")!)!)
        .resizable()
}

private struct ToolMark: View {
    let name: String
    var body: some View {
        if let url = Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "SidebarMarks")
            ?? Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Tour"),
           let icon = NSImage(contentsOf: url) {
            Image(nsImage: icon).renderingMode(.template).resizable().scaledToFit()
        } else {
            Image(systemName: name).resizable().scaledToFit()
        }
    }
}

private struct Marquee: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let names: [String]
    let reverse: Bool
    @State private var moving = false

    var body: some View {
        let width = CGFloat(names.count) * 64
        HStack(spacing: 10) {
            ForEach(0..<(names.count * 3), id: \.self) { index in
                ToolMark(name: names[index % names.count])
                    .frame(width: 32, height: 32)
                    .foregroundStyle(scheme.accentInk)
                    .frame(width: 54, height: 52)
                    .background(scheme.tile, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(scheme == .dark ? .white.opacity(0.09) : amber.opacity(0.16)))
            }
        }
        .fixedSize()
        .offset(x: (reverse ? -96 : -192) + (moving ? -0.5 : 0.5) * width * (reverse ? -1 : 1))
        .animation(reduceMotion ? nil : .linear(duration: 48).repeatForever(autoreverses: false), value: moving)
        .onAppear { moving = true }
        .frame(width: reverse ? 680 : 560)
        .mask(LinearGradient(colors: [.clear, .white, .white, .white, .clear], startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
    }
}

private struct ParanoiaDial: View {
    @Environment(\.colorScheme) private var scheme
    let model: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var preset: Paranoia { model.choices.preset }

    private func turn(_ value: Paranoia) {
        guard value != preset else { return }
        model.select(value)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func move(_ delta: Int) {
        let values = Paranoia.allCases
        guard let index = values.firstIndex(of: preset), values.indices.contains(index + delta) else { return }
        turn(values[index + delta])
    }

    var body: some View {
        ZStack {
            ForEach(-10...10, id: \.self) { tick in
                let major = tick.isMultiple(of: 10)
                Rectangle().fill(.primary.opacity(major ? 0.95 : 0.6))
                    .frame(width: major ? 2 : 1, height: major ? 16 : 7)
                    .offset(y: -127).rotationEffect(.degrees(Double(tick) * 6))
            }
            ForEach(Paranoia.allCases, id: \.self) { option in
                Button(option.rawValue) { turn(option) }
                    .font(.system(size: 18, weight: .bold))
                    .buttonStyle(.plain)
                    .foregroundStyle(preset == option ? scheme.accentInk : .primary)
                    .accessibilityAddTraits(preset == option ? .isSelected : [])
                    .offset(x: option.angle * 2.92, y: option == .sensible ? -150 : -75)
            }
            ZStack {
                artwork("Dial").rotationEffect(.degrees(preset.angle))
                    .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.14), value: preset)
                // The center cap stays upright as the ring turns.
                artwork("Dial").mask(Circle().scale(0.53))
            }
            .frame(width: 224, height: 224)
            .shadow(color: .black.opacity(scheme == .dark ? 0.9 : 0.24), radius: 14, y: 13)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let dx = drag.location.x - 112
                let dy = 112 - drag.location.y
                guard hypot(dx, dy) > 24 else { return }
                let angle = atan2(dx, max(0, dy)) * 180 / .pi
                turn(.preset(at: angle))
            })
            .focusable(interactions: .activate)
            .onMoveCommand { direction in
                if direction == .left { move(-1) }
                if direction == .right { move(1) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Paranoia")
            .accessibilityValue(preset.rawValue)
            .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
        }
        .frame(width: 480, height: 336)
        .padding(.bottom, -56)
    }
}

struct MigrationActivityBar: View {
    var body: some View {
        ProgressView()
            .progressViewStyle(.linear)
            // The indeterminate macOS bar ignores colored tints.
            .tint(.white)
            .colorMultiply(amber)
            .accessibilityLabel("Installation in progress")
    }
}

struct DoctorCommand: View {
    @Environment(\.colorScheme) private var scheme
    let state: OnboardingShell.State
    @State private var copied = false

    var body: some View {
        if let command = state.command {
            VStack(spacing: 8) {
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(command, forType: .string)
                } label: {
                    HStack(spacing: 22) {
                        Text("$").foregroundStyle(scheme.accentInk)
                        Text(command)
                        Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(scheme.supportingInk)
                    }.font(.system(size: 21, weight: .medium, design: .monospaced)).padding(20)
                    .background(scheme.tile, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain).help("Copy " + command)
                    .accessibilityLabel((copied ? "Copied " : "Copy ") + command)
                if state == .ready {
                    Text("In a new shell").italic().foregroundStyle(scheme.supportingInk)
                } else if state == .failed {
                    Text("Couldn’t verify the fix. Use the full path above.").foregroundStyle(scheme.supportingInk)
                }
            }
        }
    }
}

enum GitHubExample: String, CaseIterable {
    case list = "gh pr list"
    case create = "gh pr create"
    case token = "gh auth token"

    var action: String {
        switch self {
        case .list: "Read pull requests"
        case .create: "Open a pull request"
        case .token: "Reveal a token"
        }
    }

    func automatic(for preset: Paranoia) -> Bool {
        let operation: SecretGateRequestClassification = switch self {
        case .list: .readOnly
        case .create: .mutating
        case .token: .secretDump
        }
        return preset.defaultAccess(for: .gh).allows(operation)
    }
}

private struct GitHubDemo: View {
    let preset: Paranoia
    @Environment(\.colorScheme) private var scheme
    @State private var command = GitHubExample.create
    @State private var decision: Bool?

    private var automatic: Bool { command.automatic(for: preset) }

    private var title: String {
        if automatic { return "Allowed automatically" }
        if let decision { return decision ? "Allowed once" : "Request denied" }
        switch command {
        case .list: return "Let ChatGPT read PRs?"
        case .create: return "Let ChatGPT open a PR?"
        case .token: return "Reveal your GitHub token?"
        }
    }

    private var detail: String {
        if decision == false { return "ChatGPT can’t complete this request." }
        switch command {
        case .list: return "Read pull requests in example/project."
        case .create: return "Open a pull request in example/project."
        case .token: return "Anyone with the token can use it directly."
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                Text("What can your agent do?").font(.system(size: 36, weight: .bold))
                Text("You trust ChatGPT to read your pull requests. Should it be able to open one?\nWhat about printing your GitHub token?")
                    .font(.system(size: 17)).foregroundStyle(scheme.supportingInk)
            }
            HStack(spacing: 22) {
                VStack(spacing: 4) {
                    Text("Terminal").font(.headline).foregroundStyle(.white.opacity(0.8))
                        .overlay(alignment: .leading) {
                            HStack(spacing: 6) {
                                ForEach([Color.red, .yellow, .green], id: \.self) { color in
                                    Circle().fill(color).frame(width: 10, height: 10)
                                }
                            }.offset(x: -110).accessibilityHidden(true)
                        }.padding(.bottom, 8)
                    ForEach(GitHubExample.allCases, id: \.self) { item in
                        Button {
                            command = item
                            decision = nil
                        } label: {
                            HStack {
                                Text("$").foregroundStyle(amber)
                                Text(item.rawValue)
                                Spacer()
                                Image(systemName: "return").foregroundStyle(.white.opacity(0.7))
                            }
                            .font(.system(size: 16, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 42)
                            .background(amber.opacity(item == command ? 0.25 : 0), in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Preview \(item.rawValue)")
                        .accessibilityAddTraits(item == command ? .isSelected : [])
                    }
                }
                .padding(14).frame(width: 318, height: 200)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 18))

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        artwork("ChatGPT").frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
                        Text("ChatGPT").font(.headline)
                        Spacer()
                        Text("Verified launcher").foregroundStyle(scheme.supportingInk)
                    }
                    Text(title).font(.system(size: 20, weight: .bold))
                    Text(detail).font(.system(size: 15)).foregroundStyle(scheme.supportingInk)
                    Spacer(minLength: 0)
                    if !automatic && decision == nil {
                        HStack {
                            Button("Deny") { decision = false }
                            Spacer()
                            Button("Allow Once") { decision = true }.buttonStyle(.borderedProminent)
                        }.controlSize(.large)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(20).frame(width: 335, height: 200)
                .background(.background, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.12)))
                .accessibilityElement(children: .contain)
            }
            Text("Try a command with the \(preset.rawValue) defaults. This preview won’t change your rules.")
                .foregroundStyle(scheme.supportingInk)
        }
    }
}

private struct BlessingDemo: View {
    private enum Step { case review, endorsed, edited }
    @State private var step = Step.review

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("One script. One exception.").font(.title.bold())
            Text("Give ChatGPT permission to deploy to staging without giving it general AWS write access.")
            VStack(alignment: .leading, spacing: 8) {
                Text("deploy.sh").font(.headline)
                Divider()
                Text("# --- irnbru\n# policies:\n#   aws: write\n# ---")
                    .foregroundStyle(.secondary)
                Text("aws ecs update-service --cluster \(step == .edited ? "production" : "staging") \\\n  --service web --force-new-deployment")
            }
            .font(.body.monospaced()).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            switch step {
            case .review:
                Text("In `bru bless ./deploy.sh`, review the script and endorse ChatGPT. Keep the target in the script itself.")
                Button("Preview Endorsement") { step = .endorsed }
            case .endorsed:
                Text("ChatGPT can now run `bru run ./deploy.sh` with the reviewed permissions. What if it edits the target?")
                Button("Change to Production") { step = .edited }
            case .edited:
                Text("The script changed. IrnBru requires a new review before the script can use the blessing.")
                Button("Reset Example") { step = .review }
            }
        }
        .multilineTextAlignment(.leading).padding(22).frame(width: 430)
    }
}

struct OnboardingTour: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var model: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scripts = false
    @State private var disclosure = false
    private var preset: Paranoia { model.choices.preset }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if !model.showingDetails { page.id(model.step).transition(.opacity) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.step)
            Divider()
            let pages = OnboardingProgress.steps(hasTools: false)
            let current = model.step == .tools ? OnboardingProgress.Step.homebrew : model.step
            HStack(spacing: 11) {
                ForEach(pages, id: \.self) { step in
                    Capsule().fill(current == step ? amber : Color.primary.opacity(0.22))
                        .frame(width: current == step ? 22 : 6, height: 6)
                        .shadow(color: current == step ? amber.opacity(0.6) : .clear, radius: 5)
                }
            }
            .frame(height: 70)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \((pages.firstIndex(of: current) ?? 0) + 1) of \(pages.count)")
        }
        .background {
            let dark = scheme == .dark
            let glow = dark
                ? [Color(red: 0.78, green: 0.31, blue: 0.04), Color(red: 0.24, green: 0.13, blue: 0.09), .clear]
                : [amber.opacity(0.35), amber.opacity(0.09), .clear]
            Color(white: dark ? (model.step == .welcome ? 0.04 : 0.095) : 1)
            EllipticalGradient(colors: glow, center: .top, startRadiusFraction: 0, endRadiusFraction: 0.52)
                .opacity(model.step == .welcome ? 0.93 : 0.7 + preset.angle / 400)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: preset)
        }
        .foregroundStyle(scheme == .dark ? Color.white : Color(white: 0.13))
        .tint(.orange)
        .multilineTextAlignment(.center)
        .disabled(model.busy)
    }

    @ViewBuilder private var page: some View {
        switch model.step {
        case .welcome:
            VStack(spacing: 0) {
                artwork("Icon").frame(width: 158, height: 158)
                    .clipShape(RoundedRectangle(cornerRadius: 34))
                    .overlay(RoundedRectangle(cornerRadius: 34).stroke(LinearGradient(colors: [amber, .clear, .white.opacity(0.2)], startPoint: .top, endPoint: .bottom), lineWidth: 2))
                    .shadow(color: amber.opacity(scheme == .dark ? 0.55 : 0.32), radius: scheme == .dark ? 6 : 24, y: -3)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.7 : 0.18), radius: 16, y: 10)
                    .padding(.bottom, 15)
                Text("Welcome to IrnBru").font(.system(size: 50, weight: .bold))
                Text("Homebrew, rebuilt for agents.").font(.system(size: 23)).foregroundStyle(scheme.supportingInk)
                    .padding(.bottom, 24)
                Marquee(names: ["gh", "python", "docker", "nodedotjs", "rust", "npm", "railway", "az", "gcloud", "firebase", "supabase", "fly"], reverse: false)
                Marquee(names: ["aws", "git", "go", "cf", "vercel", "swift", "ruby", "kubernetes", "apple.terminal", "doctl", "hog", "terminal.fill"], reverse: true)
                    .padding(.top, 12)
            }
        case .demo: GitHubDemo(preset: preset)
        case .install:
            VStack(spacing: 18) {
                artwork("Icon").frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 21))
                Text("Protect your tools").font(.system(size: 36, weight: .bold))
                Text("A macOS helper installs approved packages as root under `/opt/bru`.\nYour agent can use them without being able to overwrite them.")
                    .font(.system(size: 17))
                Text("The helper also handles credential requests. Keep IrnBru in the menu bar.")
                    .foregroundStyle(scheme.supportingInk)
                if model.touchIDAvailable {
                    Toggle("Require Touch ID for approvals", isOn: $model.choices.touchID)
                        .toggleStyle(.switch).fixedSize().font(.headline)
                }
                if !model.helperMessage.isEmpty {
                    Text(model.helperMessage).lineLimit(2).frame(maxWidth: 640).foregroundStyle(scheme.supportingInk)
                }
            }
        case .paranoia:
            VStack(spacing: 16) {
                Text("Configure your Paranoia").font(.system(size: 36, weight: .bold))
                HStack(spacing: 6) {
                    ParanoiaDial(model: model)
                    VStack(spacing: 0) {
                        ForEach(GitHubExample.allCases, id: \.self) { item in
                            rule(item.action, automatic: item.automatic(for: preset))
                            Divider()
                        }
                        rule("Delete a repository", automatic: preset.defaultAccess(for: .gh).allows(.mutating))
                        Divider()
                        rule("Install a package", automatic: preset == .yolo)
                    }
                    .padding(.horizontal, 15).frame(width: 252)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
                }
                VStack(spacing: 6) {
                    Text(preset.summary).font(.system(size: 19, weight: .bold))
                    Text(preset.detail).font(.system(size: 16)).foregroundStyle(scheme.supportingInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .keychain: approvals
        case .homebrew: migration
        case .tools: EmptyView()
        case .finish:
            VStack(spacing: 18) {
                artwork("Icon").frame(width: 90, height: 90).clipShape(RoundedRectangle(cornerRadius: 20))
                switch model.shell {
                case .checking, .updating:
                    ProgressView(model.shell == .checking ? "Checking your shell…" : "Updating and checking your shell…")
                case .offer(let edit):
                    Text("One last thing").font(.system(size: 36, weight: .bold))
                    Text(edit.homebrewFirst
                         ? "Your shell checks Homebrew first.\nAdd this line to ~/\(edit.path) to prefer IrnBru’s tools in new shells."
                         : "Your shell can’t find IrnBru’s bru command.\nAdd this line to ~/\(edit.path) to use bru in new shells.")
                        .font(.title3).foregroundStyle(scheme.supportingInk)
                    Text(edit.line).font(.system(size: 17, weight: .medium, design: .monospaced))
                        .padding(18).background(scheme.tile, in: RoundedRectangle(cornerRadius: 16))
                default:
                    Text("Ready when you are").font(.system(size: 36, weight: .bold))
                    Text("Check your setup in Terminal.").font(.title3).foregroundStyle(scheme.supportingInk)
                    DoctorCommand(state: model.shell)
                    Button("Try Blessed Scripts") { scripts.toggle() }
                        .popover(isPresented: $scripts) { BlessingDemo() }
                }
            }
        }
    }

    private func rule(_ name: String, automatic: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(automatic ? "Allow" : "Ask").bold()
                .foregroundStyle(automatic ? (scheme == .dark ? Color.mint : Color(red: 0, green: 0.42, blue: 0.3)) : scheme.accentInk)
        }
        .font(.system(size: 14)).frame(height: 42)
        .accessibilityElement(children: .combine)
    }

    private var approvals: some View {
        VStack(spacing: 16) {
            Text("Make it yours").font(.system(size: 32, weight: .bold))
            Text("Starting with \(preset.rawValue). You can change these settings later.").font(.title3).foregroundStyle(scheme.supportingInk)
            VStack(spacing: 12) {
                HStack {
                    Label("Remember matching approvals", systemImage: "clock")
                    Spacer()
                    Picker("Remember matching approvals", selection: Binding<ApprovalDuration?>(
                        get: { model.choices.settings.rememberApprovals ? model.choices.settings.approvalDuration : nil },
                        set: { duration in
                            model.choices.settings.rememberApprovals = duration != nil
                            if let duration { model.choices.settings.approvalDuration = duration }
                        })) {
                        Text("Never").tag(nil as ApprovalDuration?)
                        ForEach(ApprovalDuration.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }.labelsHidden().fixedSize()
                }
                Divider()
                LabeledContent("Sync new credentials with iCloud Keychain") {
                    Toggle("Sync credentials", isOn: $model.choices.settings.syncEnabled).labelsHidden()
                }
                LabeledContent("Let approved tools use new credentials while locked") {
                    Toggle("Access while locked", isOn: $model.choices.settings.accessibleAfterFirstUnlock).labelsHidden()
                }
            }
            .toggleStyle(.switch).font(.system(size: 15, weight: .medium))
            .padding(22).frame(width: 570).background(Color.primary.opacity(scheme == .dark ? 0.07 : 0.045), in: RoundedRectangle(cornerRadius: 20))
            Text(model.choices.settings.rememberApprovals ? "Matching requests from the same launcher restart the timer.\nLocked access begins after the first unlock." : "Each request that needs approval will ask again.\nLocked access begins after the first unlock.").foregroundStyle(scheme.supportingInk)
            Button("See a token request") { disclosure.toggle() }
                .popover(isPresented: $disclosure) {
                    artwork("Credentials").scaledToFit().frame(width: 390).padding()
                        .accessibilityLabel("A request to reveal a GitHub token requires approval")
                }
        }
    }

    private var migration: some View {
        VStack(spacing: 12) {
            artwork(preset.rawValue).scaledToFit().frame(height: 140).shadow(color: .black.opacity(scheme == .dark ? 0.33 : 0.16), radius: 12, y: 6)
            Text(model.tools.isEmpty && model.packageCount == 0 ? "Nothing to migrate" : "Bring your tools along")
                .font(.system(size: 32, weight: .bold))
            Text(model.tools.isEmpty && model.packageCount == 0 ? "You can add packages from the sidebar later." : preset.recommendation)
                .font(.title3).foregroundStyle(scheme.supportingInk)
            if !model.tools.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(41)), count: min(12, model.tools.count)), spacing: 10) {
                    ForEach(model.tools, id: \.self) { name in
                        let selected = !model.excluded.contains(name)
                        Button {
                            if selected { model.excluded.insert(name) } else { model.excluded.remove(name) }
                        } label: {
                            let tool = ManagedPackage(installName: name)
                            ToolMark(name: tool == .keyring ? "key.fill" : tool?.rawValue ?? "shippingbox")
                                .frame(width: 23, height: 23).padding(9)
                                .foregroundStyle(selected ? scheme.accentInk : .secondary)
                                .background(scheme.tile, in: RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .topTrailing) {
                                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(scheme == .dark ? Color.black : Color.white, scheme.accentInk).offset(x: 4, y: -4) }
                                }
                        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.vertical, 8)
            }
            if !model.tools.isEmpty || model.packageCount > 0 {
                let count = model.tools.count - model.excluded.count
                Text("\(count) of \(model.tools.count) hardened tools · \(model.selectedPackages) of \(model.packageCount) other packages selected")
                    .foregroundStyle(scheme.supportingInk)
            }
        }.padding(.bottom, 56)
    }
}
