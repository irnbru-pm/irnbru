import SwiftUI
import ServiceManagement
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

    var approvalReuse: String {
        switch self {
        case .yolo: "Matching approvals last 10 minutes."
        case .sensible: "IrnBru remembers matching approvals for 5 minutes."
        case .paranoid: "IrnBru starts with approval reuse off."
        }
    }

    func recommends(_ name: String) -> Bool {
        switch self {
        case .yolo: false
        case .sensible:
            ["bash", "zsh", "dash", "fish", "ksh", "mksh", "nushell", "powershell", "tcsh",
             "python", "pypy", "pypy3", "ruby", "perl", "php", "lua", "luajit", "tcl-tk", "openjdk",
             "node", "go", "rust", "jq", "npm", "pnpm", "yarn", "uv", "bun", "deno",
             "git", "git-lfs", "openssh", "make", "just", "direnv", "mise", "asdf", "tmux"]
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
    var goingBack = false
    var pageTravel: CGFloat { goingBack ? -48 : 48 }
    var choices = SetupChoices(.sensible)
    var touchIDAvailable = false
    var helperMessage = ""
    var helperAwaitingApproval = false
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

struct HelperProgressView: View {
    let model: SetupModel
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.helperAwaitingApproval ? "Waiting for your approval…" : "Checking the IrnBru helper…")
                    .font(.title3.bold())
            }
            Text("In System Settings, open **Login Items & Extensions** and turn on **IrnBru** under **Background App Activity**. Then return to IrnBru.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            artwork("HelperApproval")
                .scaledToFit()
                .frame(height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("The IrnBru switch is on the right side of the row.")
            HStack {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings…") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
            .disabled(!model.helperAwaitingApproval)
        }
        .frame(width: 396)
        .padding(24)
    }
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

    var body: some View {
        // Drive scrolling independently, but inherit the page transition.
        // Clearing the transaction makes the tiles jump to the end of the slide.
        let tiles = row
        let width = CGFloat(names.count) * 64
        TimelineView(.animation(paused: reduceMotion)) { _ in
            let phase = reduceMotion ? 0.5 : CACurrentMediaTime().truncatingRemainder(dividingBy: 48) / 48
            tiles.offset(x: (reverse ? -96 : -192) + (0.5 - phase) * width * (reverse ? -1 : 1))
        }
        .frame(width: reverse ? 680 : 560)
        .mask(LinearGradient(colors: [.clear, .white, .white, .white, .clear], startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
    }

    private var row: some View {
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

enum OnboardingCommand: String {
    case list = "gh pr list"
    case create = "gh pr create"
    case buckets = "aws s3 ls"
    case makeBucket = "aws s3 mb s3://demo"
    case removeBucket = "aws s3 rb s3://demo"
    case apps = "flyctl apps list"
    case deploy = "flyctl deploy"
    case destroyApp = "flyctl apps destroy demo"
    case token = "gh auth token"
    case delete = "gh repo delete"
    case install = "bru install node"
    case npm = "npm install -g typescript"
    case cargo = "cargo install ripgrep"

    func automatic(for preset: Paranoia) -> Bool {
        switch self {
        case .install, .npm, .cargo:
            return preset == .yolo
        case .buckets, .makeBucket, .removeBucket:
            return preset.defaultAccess(for: .aws).allows(self == .buckets ? .readOnly : .mutating)
        case .apps, .deploy, .destroyApp:
            return preset.defaultAccess(for: .fly).allows(self == .apps ? .readOnly : .mutating)
        case .list, .create, .token, .delete:
            let arguments = rawValue.split(separator: " ").dropFirst().map(String.init)
            return preset.defaultAccess(for: .gh).allows(ghRequestClassification(arguments))
        }
    }
}

private struct CommandPreview: View {
    let preset: Paranoia
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hovering = false
    @State private var index = 0

    private static let rotation: [(read: OnboardingCommand, write: OnboardingCommand, delete: OnboardingCommand, install: OnboardingCommand)] = [
        (.list, .create, .delete, .install),
        (.buckets, .makeBucket, .removeBucket, .npm),
        (.list, .create, .delete, .install),
        (.apps, .deploy, .destroyApp, .cargo)
    ]

    private var stationary: Bool { reduceMotion || voiceOver }

    var body: some View {
        let commands = Self.rotation[stationary ? 0 : index]
        let paused = stationary || hovering
        VStack(spacing: 0) {
            rule(commands.read)
            Divider()
            rule(commands.write, delay: 0.16)
            Divider()
            rule(.token)
            Divider()
            rule(commands.delete, delay: 0.32)
            Divider()
            rule(commands.install, delay: 0.48)
        }
        .padding(.horizontal, 15).frame(width: 292)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        .onHover { hovering = $0 }
        .task(id: paused) {
            guard !paused else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3.5)) }
                catch { return }
                index = (index + 1) % Self.rotation.count
            }
        }
    }

    private func rule(_ command: OnboardingCommand, delay: Double = 0) -> some View {
        let automatic = command.automatic(for: preset)
        return HStack {
            ZStack(alignment: .leading) {
                Text(command.rawValue).monospaced().lineLimit(1).minimumScaleFactor(0.9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(command)
                    .transition(.push(from: .trailing))
            }
            .clipped()
            .animation(stationary ? nil : .easeInOut(duration: 0.36).delay(delay), value: command)
            Text(automatic ? "Allow" : "Ask").bold()
                .foregroundStyle(automatic ? (scheme == .dark ? Color.mint : Color(red: 0, green: 0.42, blue: 0.3)) : scheme.accentInk)
        }
        .font(.system(size: 14)).frame(height: 42)
        .accessibilityElement(children: .combine)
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
    static let pageDuration = 0.28
    private static let pageMotion = Animation.smooth(duration: pageDuration)

    private struct PageChange: Transition {
        // Both pages need the direction of the current navigation, even on reversal.
        let model: SetupModel

        func body(content: Content, phase: TransitionPhase) -> some View {
            let x: CGFloat = switch phase {
            case .willAppear: model.pageTravel
            case .didDisappear: -model.pageTravel
            default: 0
            }
            content.opacity(phase.isIdentity ? 1 : 0).offset(x: x)
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Bindable var model: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var disclosure = false
    private var preset: Paranoia { model.choices.preset }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if !model.showingDetails {
                    page.id(model.step).transition(PageChange(model: model))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : Self.pageMotion, value: model.step)
            .animation(reduceMotion ? nil : Self.pageMotion, value: model.showingDetails)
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
            .animation(reduceMotion ? nil : Self.pageMotion, value: current)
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
                    CommandPreview(preset: preset)
                }
                VStack(spacing: 6) {
                    Text(preset.summary).font(.system(size: 19, weight: .bold))
                    VStack(spacing: 0) {
                        Text("IrnBru’s `gh` checks your rules even when a dependency’s `postinstall` script calls it.")
                        Text(preset.approvalReuse)
                    }
                    .font(.system(size: 16)).foregroundStyle(scheme.supportingInk)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .keychain: approvals
        case .homebrew: migration
        case .tools: EmptyView()
        case .finish: FinishPage(state: model.shell)
        }
    }

    private struct FinishPage: View {
        let state: OnboardingShell.State
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var displayed: OnboardingShell.State?
        @State private var scripts = false

        var body: some View {
            VStack(spacing: 18) {
                artwork("Icon").frame(width: 90, height: 90).clipShape(RoundedRectangle(cornerRadius: 20))
                ZStack(alignment: .top) {
                    if let displayed {
                        message(displayed).transition(.opacity)
                    }
                }
                // Reserve the full command panel while the shell probe runs.
                .frame(height: 260, alignment: .top)
                .animation(reduceMotion ? nil : OnboardingTour.pageMotion, value: displayed)
            }
            .task(id: state) {
                // Fast probes skip the spinner. Keep the offer visible during a quick edit.
                if state == .checking || state == .updating {
                    try? await Task.sleep(for: .milliseconds(300))
                }
                guard !Task.isCancelled else { return }
                displayed = state
            }
        }

        @ViewBuilder private func message(_ displayed: OnboardingShell.State) -> some View {
            VStack(spacing: 18) {
                switch displayed {
                case .checking, .updating:
                    ProgressView(displayed == .checking ? "Checking your shell…" : "Updating and checking your shell…")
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
                    DoctorCommand(state: displayed)
                    Button("Try Blessed Scripts") { scripts.toggle() }
                        .popover(isPresented: $scripts) { BlessingDemo() }
                }
            }
        }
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
                Toggle(isOn: $model.choices.settings.syncEnabled) {
                    Text("Sync new credentials with iCloud Keychain").frame(maxWidth: .infinity, alignment: .leading)
                }
                Toggle(isOn: $model.choices.settings.accessibleAfterFirstUnlock) {
                    Text("Let approved tools use new credentials while locked").frame(maxWidth: .infinity, alignment: .leading)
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
        let hasTools = !model.tools.isEmpty
        let hasPackages = model.packageCount > 0
        let compact = model.tools.count > 7
        return VStack(spacing: compact ? 10 : 16) {
            artwork(preset.rawValue).scaledToFit().frame(height: compact ? 80 : 132)
                .shadow(color: .black.opacity(scheme == .dark ? 0.33 : 0.16), radius: 12, y: 6)
            Text(hasTools || hasPackages ? "Bring your tools along" : "Nothing to migrate")
                .font(.system(size: 32, weight: .bold))
            if hasTools {
                Text("Choose which tools to replace with versions that protect your credentials.")
                    .font(.title3).foregroundStyle(scheme.supportingInk)
                if model.tools.count > 14 {
                    ScrollView { toolChoices }.frame(height: 146)
                } else {
                    toolChoices
                }
            } else {
                Text(hasPackages ? "Review your Homebrew packages and choose which ones to bring over."
                                 : "You can add packages from the sidebar later.")
                    .font(.title3).foregroundStyle(scheme.supportingInk)
            }
            if hasTools || hasPackages {
                let tools = "\(model.tools.count - model.excluded.count) of \(model.tools.count) hardened " + (model.tools.count == 1 ? "tool" : "tools")
                let packages = "\(model.selectedPackages) of \(model.packageCount) " + (model.packageCount == 1 ? "package" : "packages")
                let counts = [hasTools ? tools : nil, hasPackages ? packages : nil].compactMap { $0 }
                Text(counts.joined(separator: " · ") + " selected")
                    .foregroundStyle(scheme.supportingInk)
            }
        }
    }

    private var toolChoices: some View {
        let columns = model.tools.count > 7 ? min(7, (model.tools.count + 1) / 2) : 7
        return VStack(spacing: 12) {
            ForEach(Array(stride(from: 0, to: model.tools.count, by: columns)), id: \.self) { start in
                HStack(spacing: 8) {
                    ForEach(model.tools.dropFirst(start).prefix(columns), id: \.self) { name in
                        toolChoice(name).frame(width: 90)
                    }
                }
            }
        }.padding(.top, 4)
    }

    private func toolChoice(_ name: String) -> some View {
        let selected = !model.excluded.contains(name)
        let tool = ManagedPackage(installName: name)
        return Button {
            if selected { model.excluded.insert(name) } else { model.excluded.remove(name) }
        } label: {
            VStack(spacing: 6) {
                ToolMark(name: tool == .keyring ? "key.fill" : tool?.rawValue ?? "shippingbox")
                    .frame(width: 23, height: 23).padding(9)
                    .background(scheme.tile, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(scheme == .dark ? Color.black : Color.white, scheme.accentInk)
                                .offset(x: 4, y: -4)
                        }
                    }
                Text(tool?.rawValue ?? name)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
            }.foregroundStyle(selected ? scheme.accentInk : .secondary)
        }.buttonStyle(.plain).help(name).accessibilityLabel(tool?.name ?? name)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
