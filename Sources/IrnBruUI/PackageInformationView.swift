import AppKit

// Informational catalog metadata only; never input to an installation or approval decision.
struct PackageInformation: Sendable {
    let description: String
    let homepage: URL?

    static func homepageURL(_ value: String?) -> URL? {
        guard let value, value.utf8.count <= 2048,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func decode(_ data: Data) throws -> Self {
        struct Metadata: Decodable { let desc: String?; let homepage: String? }
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        let description = String((metadata.desc ?? "Description unavailable.").prefix(2048))
            .components(separatedBy: .controlCharacters).joined(separator: " ")
        return Self(description: description, homepage: homepageURL(metadata.homepage))
    }

    static func load(_ name: String) async throws -> Self {
        if ["az", "azure-cli"].contains(name) { return Self(description: "Azure CLI with protected user login.", homepage: URL(string: "https://learn.microsoft.com/cli/azure/")) }
        if name == "doctl" { return Self(description: "DigitalOcean CLI with protected contexts.", homepage: URL(string: "https://docs.digitalocean.com/reference/doctl/")) }
        if name == "vercel" { return Self(description: "Vercel CLI with protected login.", homepage: URL(string: "https://vercel.com/docs/cli")) }
        if name == "firebase-cli" { return Self(description: "Firebase CLI with protected login.", homepage: URL(string: "https://firebase.google.com/docs/cli")) }
        if name == "hog" { return Self(description: "PostHog CLI with protected login.", homepage: URL(string: "https://posthog.com/docs/cli")) }
        if name == "supabase" { return Self(description: "Supabase CLI with protected login.", homepage: URL(string: "https://supabase.com/docs/reference/cli")) }
        if name == "keyring" { return Self(description: "Store and retrieve secrets by service and account.", homepage: URL(string: "https://keyring.readthedocs.io")) }
        if name == "railway" { return Self(description: "Railway CLI with protected login.", homepage: URL(string: "https://docs.railway.com/cli")) }
        if name == "flyctl" { return Self(description: "Fly.io CLI with protected login and execution control.", homepage: URL(string: "https://fly.io/docs/flyctl/")) }
        if name == "gcloud-cli" { return Self(description: "Google Cloud CLI with protected user OAuth.", homepage: URL(string: "https://cloud.google.com/cli/")) }
        if name == "cloudflare-cli" {
            return Self(description: "Cloudflare CLI with protected OAuth profiles.", homepage: URL(string: "https://developers.cloudflare.com/cf/"))
        }
        if name == "gh" {
            return Self(description: "GitHub’s command-line tool.", homepage: URL(string: "https://cli.github.com"))
        }
        if name == "awscli" {
            return Self(description: "Manage AWS services from the command line.", homepage: URL(string: "https://aws.amazon.com/cli/"))
        }
        guard !name.isEmpty, name.utf8.count <= 128,
              name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || "+-_.@".utf8.contains($0) }),
              !name.contains(".."), !name.hasPrefix(".") else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 10; config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: PackageMetadataRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: URL(string: "https://formulae.brew.sh/api/formula/\(name).json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= 2 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try decode(data)
    }
}

private final class PackageMetadataRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor public final class PackageInformationView: NSView {
    let descriptionLabel = NSTextField(wrappingLabelWithString: "")
    let homepageButton = NSButton(title: "", target: nil, action: nil)
    private let compact: Bool
    private var homepage: URL?
    private var name = ""
    private var task: Task<Void, Never>?
    private var cache: [String: PackageInformation] = [:]

    public override convenience init(frame: NSRect) {
        self.init(frame: frame, compact: false)
    }

    public init(frame: NSRect, compact: Bool) {
        self.compact = compact
        super.init(frame: frame)
        descriptionLabel.font = .systemFont(ofSize: 13)
        descriptionLabel.textColor = .secondaryLabelColor
        descriptionLabel.maximumNumberOfLines = compact ? 1 : 3
        descriptionLabel.lineBreakMode = compact ? .byTruncatingTail : .byWordWrapping
        descriptionLabel.isSelectable = true
        descriptionLabel.frame = NSRect(x: 8, y: compact ? 6 : 34, width: frame.width - 16, height: compact ? 18 : 56)
        descriptionLabel.autoresizingMask = [.width]
        addSubview(descriptionLabel)
        if compact {
            homepageButton.frame = NSRect(x: frame.width - 32, y: frame.height - 28, width: 24, height: 24)
            homepageButton.autoresizingMask = [.minXMargin, .minYMargin]
            homepageButton.image = NSImage(systemSymbolName: "house", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            homepageButton.imagePosition = .imageOnly
            homepageButton.contentTintColor = .irnBruAccentInk
        } else {
            homepageButton.frame = NSRect(x: 8, y: 6, width: frame.width - 16, height: 24)
            homepageButton.autoresizingMask = [.width]
            homepageButton.alignment = .left
        }
        homepageButton.isBordered = false
        homepageButton.target = self; homepageButton.action = #selector(openHomepage)
        homepageButton.isHidden = true
        addSubview(homepageButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { task?.cancel() }

    public func show(package: String?) {
        task?.cancel(); task = nil
        name = package ?? ""
        homepage = nil; homepageButton.isHidden = true
        guard let package else { descriptionLabel.stringValue = "Select a package to see its description and homepage."; return }
        if let information = cache[package] { display(information); return }
        descriptionLabel.stringValue = "Loading package information…"
        task = Task.detached { [weak self] in
            let information = try? await PackageInformation.load(package)
            guard !Task.isCancelled else { return }
            // NSAlert runs a modal loop; ordinary main-queue work can wait until it closes.
            RunLoop.main.perform(inModes: [.common, .modalPanel]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.name == package else { return }
                    self.cache[package] = information
                    self.display(information)
                }
            }
        }
    }

    public func show(description: String?, homepage: String?) {
        task?.cancel(); task = nil; name = ""
        let description = String((description ?? "Description unavailable.").prefix(2048))
            .components(separatedBy: .controlCharacters).joined(separator: " ")
        display(PackageInformation(description: description, homepage: PackageInformation.homepageURL(homepage)))
    }

    private func display(_ information: PackageInformation?) {
        descriptionLabel.stringValue = information?.description ?? "Package information unavailable. You can still review this operation."
        descriptionLabel.toolTip = descriptionLabel.stringValue
        homepage = information?.homepage
        homepageButton.isHidden = homepage == nil
        if let homepage {
            if compact {
                homepageButton.toolTip = homepage.absoluteString
            } else {
                homepageButton.attributedTitle = NSAttributedString(string: homepage.absoluteString, attributes: [
                    .foregroundColor: NSColor.irnBruAccentInk, .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .font: NSFont.systemFont(ofSize: 13)
                ])
            }
            homepageButton.setAccessibilityLabel("Homepage: \(homepage.absoluteString)")
        }
    }
    @objc private func openHomepage() {
        if let homepage { NSWorkspace.shared.open(homepage) }
    }
}
