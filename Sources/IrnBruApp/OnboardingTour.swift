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
        case .yolo: "The closest IrnBru gets to the Homebrew experience."
        case .sensible: "Let agents read. Ask before making changes."
        case .paranoid: "Ask me every time, even for reads and retries."
        }
    }

    var detail: String {
        switch self {
        case .yolo: "Agents can list resources, install packages and delete data without asking.\nIrnBru still asks before revealing secrets or running unknown commands."
        case .sensible: "Verified agents can list resources. Installing a package or deleting data needs approval.\nIrnBru remembers matching approvals for 5 minutes."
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

enum ApprovalExample: String, CaseIterable {
    case packages = "Packages", issue = "GitHub", bucket = "AWS"

    var title: String {
        switch self {
        case .packages: "Can ChatGPT install a package?"
        case .issue: "Can Claude open a GitHub issue?"
        case .bucket: "Can Grok Bot delete an S3 bucket?"
        }
    }

    func explanation(touchIDAvailable: Bool) -> String {
        switch self {
        case .packages where touchIDAvailable: "An agent with screen access can click Install. Only you can use Touch ID."
        case .packages: "Review the package and its dependencies before your agent installs anything."
        case .issue: "Let your agent read issues freely, but ask before it posts in your name."
        case .bucket: "Let your agent list files, but ask before it deletes a bucket in production."
        }
    }

    func imageName(touchID: Bool) -> String {
        let name = switch self {
        case .packages: "Packages"
        case .issue: "Issue"
        case .bucket: "Bucket"
        }
        return (touchID ? "" : "Click") + name
    }
}

private struct ApprovalExamples: View {
    @Bindable var model: SetupModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var example = ApprovalExample.packages
    @State private var manuallySelected = false

    var body: some View {
        let playing = !reduceMotion && !voiceOver && !manuallySelected && !model.busy
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                Text(example.title).font(.system(size: 32, weight: .bold))
                Text(example.explanation(touchIDAvailable: model.touchIDAvailable)).font(.title3).foregroundStyle(scheme.supportingInk)
                artwork(example.imageName(touchID: model.touchIDAvailable && model.choices.touchID))
                    .scaledToFit().frame(height: 230)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.33 : 0.15), radius: 12, y: 8)
                    .accessibilityHidden(true)
            }
            .id(example)
            .transition(.opacity)
            HStack(spacing: 6) {
                ForEach(ApprovalExample.allCases, id: \.self) { item in
                    Button {
                        manuallySelected = true
                        example = item
                    } label: {
                        Text(item.rawValue).font(.headline)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .foregroundStyle(item == example ? scheme.accentInk : scheme.supportingInk)
                            .background(item == example ? scheme.tile : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .accessibilityAddTraits(item == example ? .isSelected : [])
                }
            }
            .buttonStyle(.plain)
            if model.touchIDAvailable {
                Toggle("Require Touch ID for approvals", isOn: $model.choices.touchID)
                    .toggleStyle(.switch).fixedSize().font(.headline)
            }
            if !model.helperMessage.isEmpty {
                Text(model.helperMessage).lineLimit(2).frame(maxWidth: 640).foregroundStyle(scheme.supportingInk)
            }
        }
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                let items = ApprovalExample.allCases
                guard let index = items.firstIndex(of: example) else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    example = items[(index + 1) % items.count]
                }
            }
        }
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
        case .install: ApprovalExamples(model: model)
        case .paranoia:
            VStack(spacing: 16) {
                Text("Configure your Paranoia").font(.system(size: 36, weight: .bold))
                ParanoiaDial(model: model)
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
                    Text("Your shell can’t find IrnBru’s bru command.\nAdd this line to ~/\(edit.path) to use bru in new shells.")
                        .font(.title3).foregroundStyle(scheme.supportingInk)
                    Text(edit.line).font(.system(size: 17, weight: .medium, design: .monospaced))
                        .padding(18).background(scheme.tile, in: RoundedRectangle(cornerRadius: 16))
                default:
                    Text("Ready when you are").font(.system(size: 36, weight: .bold))
                    Text("Check your setup in Terminal.").font(.title3).foregroundStyle(scheme.supportingInk)
                    DoctorCommand(state: model.shell)
                }
            }
        }
    }

    private var approvals: some View {
        VStack(spacing: 16) {
            Text("Give your agents boundaries").font(.system(size: 32, weight: .bold))
            Text("An agent can use GitHub without seeing your token. IrnBru checks requests\nto reveal it against the rules you set for each tool.").font(.title3).foregroundStyle(scheme.supportingInk)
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
            HStack(spacing: 16) {
                Button("See a token request") { disclosure.toggle() }
                    .popover(isPresented: $disclosure) {
                        artwork("Credentials").scaledToFit().frame(width: 390).padding()
                            .accessibilityLabel("A request to reveal a GitHub token requires approval")
                    }
                Button("How Blessed Scripts work") { scripts.toggle() }
                    .popover(isPresented: $scripts) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Blessed Scripts").font(.title2.bold())
                            artwork("Agents").scaledToFit().frame(maxHeight: 195).accessibilityLabel("ChatGPT asks to delete an S3 object")
                            Text("Let an agent list S3 files but ask before deleting them. You can preapprove a reviewed cleanup script for that agent.")
                            Text("bru bless ./cleanup.sh").font(.body.monospaced()).textSelection(.enabled)
                            Text("Edits require a new review. Manage exceptions in Blessed Scripts.")
                        }.multilineTextAlignment(.leading).padding(20).frame(width: 400)
                    }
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
