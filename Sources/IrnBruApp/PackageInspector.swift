import ImageIO
import IrnBruInstallation
import IrnBruUI
import Security
import SwiftUI
import UniformTypeIdentifiers

struct PackageInspector: View {
    let row: PackagesView.Row?

    var body: some View {
        HStack(spacing: 0) {
            Divider()
                .ignoresSafeArea(.container, edges: .top)
                .accessibilityHidden(true)
            Group {
                if let row {
                    PackageInspectorDetails(row: row).id(row.tapFormula).id(row.name)
                } else {
                    ContentUnavailableView("Select a Package", systemImage: "info.circle",
                        description: Text("Select one package to see its details."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.background)
    }
}

private struct PackageInspectorDetails: View {
    let row: PackagesView.Row
    @State private var signingID: String?
    @State private var tapSource: InstalledTapFormula.Details?
    @ScaledMetric(relativeTo: .body) private var linkIconWidth = 20.0
    @State private var metadata: PackageInspectorMetadata?
    @State private var unavailable = false
    @State private var attempt = 0

    private var managedPackage: ManagedPackage? {
        row.isManagedTool ? ManagedPackage(installName: row.name) : nil
    }

    var body: some View {
        let isCloudflare = managedPackage == .cf
        let links = PackageInspectorMetadata.displayLinks(
            homepage: row.tapHomepage ?? metadata?.homepage ?? (isCloudflare ? URL(string: "https://developers.cloudflare.com/cf/") : nil),
            repository: metadata?.repository ?? (isCloudflare ? URL(string: "https://github.com/irnbru-pm/cf/tree/irnbru") : nil))
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                OpenGraphPreview(homepage: links.homepage, fallback: links.repository,
                    bundledImage: isCloudflare ? Bundle.module.url(forResource: "CloudflarePreview", withExtension: "jpg") : nil)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Text(row.packageName).font(.title2.bold()))\(Text(row.footnoteMarks).foregroundStyle(.secondary)) \(Text(row.version).foregroundStyle(.secondary))")
                        .accessibilityAddTraits(.isHeader)
                    Text(row.source).foregroundStyle(.secondary)
                    if let signingID {
                        Text("Signing ID: \(signingID)").foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let reason = row.installReason {
                        Text(verbatim: reason).foregroundStyle(.secondary)
                    }
                }
                if let summary = metadata?.summary ?? (row.description.isEmpty ? nil : row.description) {
                    Text(verbatim: summary).textSelection(.enabled)
                }
                if let homepage = links.homepage {
                    Link(destination: homepage) { linkLabel("Homepage", systemImage: "globe") }
                }
                if let repository = links.repository {
                    Link(destination: repository) { linkLabel("Source Repository", systemImage: "chevron.left.forwardslash.chevron.right") }
                }
                if let history = row.formulaRevisionHistoryURL {
                    Link(destination: history) { linkLabel("Formula History", systemImage: "clock.arrow.circlepath") }
                } else if let version = row.updateVersion, version != row.version, let notes = metadata?.releaseNotesURL {
                    Link(destination: notes) { linkLabel("Release Notes", systemImage: "doc.text") }
                }
                if let folder = PackageInspectorMetadata.installedFolder(managedPackage?.storageName ?? row.name, digest: row.installedDigest) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    } label: {
                        linkLabel("Reveal in Finder", systemImage: "folder")
                    }
                    .buttonStyle(.link)
                    .help(folder.path)
                }
                if row.tapFormula != nil {
                    if let details = tapSource {
                        Link(destination: details.page) { linkLabel("Open Formula on GitHub", systemImage: "arrow.up.right") }
                        DisclosureGroup("Formula Source") {
                            Text(verbatim: details.source)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if unavailable {
                        Text("Formula source is unavailable.").foregroundStyle(.secondary)
                        Button("Retry") { unavailable = false; attempt += 1 }.buttonStyle(.link).foregroundStyle(Color(nsColor: .irnBruAccentInk))
                    } else {
                        ProgressView("Loading formula…").controlSize(.small)
                    }
                } else if let metadata {
                    let files = metadata.configFiles(package: row.name)
                    if !files.isEmpty {
                        Divider()
                        Text("Configuration Files").font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(files, id: \.self) { file in
                            Button {
                                let workspace = NSWorkspace.shared
                                guard let editor = workspace.urlForApplication(toOpen: .plainText)
                                    ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
                                    NSSound.beep()
                                    return
                                }
                                workspace.open([file], withApplicationAt: editor, configuration: .init(), completionHandler: nil)
                            } label: {
                                linkLabel(file.path, systemImage: "doc.text")
                            }
                            .buttonStyle(.link)
                            .help("Open \(file.lastPathComponent) in the default text editor")
                        }
                    }
                    Divider()
                    DisclosureGroup {
                        Text(verbatim: metadata.json)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                    } label: {
                        Text("Full \(metadata.source.rawValue) Metadata").padding(.trailing, 24)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topTrailing) {
                        if let page = metadata.source.pageURL(for: row.name) {
                            Link(destination: page) {
                                Label("Open Package on \(metadata.source.rawValue)", systemImage: "arrow.up.right")
                                    .labelStyle(.iconOnly)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 18, alignment: .trailing)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 3)
                            .help("Open Package on \(metadata.source.rawValue)")
                        }
                    }
                } else if unavailable {
                    Text("Package metadata is unavailable.").foregroundStyle(.secondary)
                    Button("Retry") {
                        unavailable = false
                        attempt += 1
                    }
                    .buttonStyle(.link).foregroundStyle(Color(nsColor: .irnBruAccentInk))
                } else if !isCloudflare {
                    ProgressView("Loading package metadata…").controlSize(.small)
                }
                if let customization = row.customization {
                    Text(verbatim: "† " + customization)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let deadline = row.deferredUntil {
                    Text("‡ Upgrade All skips this new major version until \(deadline.formatted(date: .abbreviated, time: .shortened)) or a patch release arrives. To upgrade now, select this package and click Upgrade Selected.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .task(id: row) {
            signingID = nil
            guard row.source == PackagesView.Row.vendorSource else { return }
            let identifier = await PackageInspectorMetadata.signingIdentifier(row.name)
            if !Task.isCancelled { signingID = identifier }
        }
        .task(id: attempt) {
            guard !isCloudflare else { return }
            do {
                if let formula = row.tapFormula {
                    let result = try await formula.fetch()
                    try Task.checkCancellation()
                    tapSource = result
                    return
                }
                let isCask = row.source == "Homebrew cask" || [.az, .gcloud, .vercel].contains(managedPackage)
                let result = try await PackageInspectorMetadata.fetch(row.name, isCask: isCask)
                try Task.checkCancellation()
                metadata = result
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }

    private func linkLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).frame(width: linkIconWidth)
        }
        .foregroundStyle(Color(nsColor: .irnBruAccentInk))
    }
}

extension PackagesView.Row {
    var formulaRevisionHistoryURL: URL? {
        let revisionSuffix = #/(.+)_([0-9]+)/#
        guard source == Self.homebrewCoreSource, BottlePlan.validName(name),
              let update = updateVersion?.wholeMatch(of: revisionSuffix),
              let newRevision = Int(update.2) else { return nil }
        let installed = version.wholeMatch(of: revisionSuffix)
        guard (installed?.1 ?? version[...]) == update.1,
              newRevision > (installed.flatMap { Int($0.2) } ?? 0) else { return nil }

        var directory = URL(string: "https://github.com/Homebrew/homebrew-core/commits/HEAD/Formula")!
        if let first = name.first, first.isLetter {
            directory.append(component: name.hasPrefix("lib") ? "lib" : String(first))
        }
        return directory.appending(component: "\(name).rb")
    }
}

struct OpenGraphPreview: View {
    static let aspectRatio: CGFloat = 1200.0 / 630.0

    let homepage: URL?
    var imagePage: URL? = nil
    var fallback: URL? = nil
    var bundledImage: URL? = nil
    @State private var image: CGImage?
    @State private var loadedPage: URL?

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 8)
        let destination = homepage ?? fallback
        let page = imagePage ?? destination
        let linkTitle = homepage == nil ? "Open Source Repository" : "Open Project Homepage"
        Color.accentColor.opacity(0.08)
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
            .overlay {
                if let destination, let image, loadedPage == page {
                    Link(destination: destination) {
                        Color.clear
                            .overlay {
                                Image(image, scale: 1, label: Text(linkTitle)).resizable().scaledToFill()
                            }
                            .contentShape(outline)
                    }
                    .buttonStyle(.plain)
                    .help(linkTitle)
                }
            }
            .clipShape(outline)
            .overlay {
                outline.strokeBorder(.gray.opacity(0.26), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .task(id: page) {
                guard let page, loadedPage != page else { return }
                if let bundledImage, let source = CGImageSourceCreateWithURL(bundledImage as CFURL, nil),
                   let local = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    image = local
                    loadedPage = page
                    return
                }
                var preview = await PackageInspectorMetadata.preview(for: page)
                if preview == nil, !Task.isCancelled, let fallback, fallback != page {
                    preview = await PackageInspectorMetadata.preview(for: fallback)
                }
                guard !Task.isCancelled, let preview else { return }
                image = preview
                loadedPage = page
            }
    }
}

struct PackageInspectorMetadata {
    enum Source: String {
        case pkgSo = "pkg.so"
        case homebrew = "Homebrew"
        case homebrewCask = "Homebrew Cask"

        func pageURL(for name: String) -> URL? {
            guard BottlePlan.validName(name) else { return nil }
            let base = self == .pkgSo ? "https://pkg.so/brew/"
                : self == .homebrewCask ? "https://formulae.brew.sh/cask/" : "https://formulae.brew.sh/formula/"
            return URL(string: base)!.appending(component: name)
        }
    }

    let source: Source
    let json: String
    let summary: String?
    let homepage: URL?
    let repository: URL?
    private let configPaths: [String]

    init(data: Data, source: Source = .pkgSo) throws {
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotDecodeContentData)
        }
        guard !document.isEmpty, document["error"] == nil else { throw URLError(.cannotDecodeContentData) }
        self.source = source
        let details = document["data"] as? [String: Any]
        summary = source != .pkgSo ? document["desc"] as? String
            : document["summary"] as? String ?? details?["summary"] as? String
        homepage = Self.webURL(document["homepage"] as? String ?? details?["homepage"] as? String)
        repository = Self.webURL(document["repository"] as? String ?? details?["repository"] as? String)
        let locations = details?["configFileLocations"] as? [String: Any]
        configPaths = ["macos", "darwin", "unix"].flatMap { key -> [String] in
            if let paths = locations?[key] as? [String] { return paths }
            return (locations?[key] as? String).map { [$0] } ?? []
        }
        json = String(decoding: try JSONSerialization.data(withJSONObject: document,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func displayLinks(homepage: URL?, repository: URL?) -> (homepage: URL?, repository: URL?) {
        if let repository {
            return (homepage == repository ? nil : homepage, repository)
        }
        if let homepage, let host = homepage.host?.lowercased(),
           homepage.path().split(separator: "/").count >= 2,
           host.hasPrefix("gitlab.") || ["github.com", "bitbucket.org", "codeberg.org", "git.sr.ht"].contains(host) {
            return (nil, homepage)
        }
        return (homepage, nil)
    }

    var releaseNotesURL: URL? {
        for case let url? in [repository, homepage] where url.host?.lowercased() == "github.com" {
            guard let match = url.path().wholeMatch(of: #/\/([\w-]+)\/([\w.-]+)\/?/#) else { continue }
            var repo = String(match.2)
            if repo.hasSuffix(".git") { repo.removeLast(4) }
            guard !repo.isEmpty, repo != ".", repo != ".." else { continue }
            return URL(string: "https://github.com/\(match.1)/\(repo)/releases/latest")
        }
        return nil
    }

    @concurrent static func signingIdentifier(_ name: String, prefix: URL = URL(filePath: "/opt/bru")) async -> String? {
        guard let folder = installedFolder(name, prefix: prefix) else { return nil }
        let executable = folder.appending(path: "bin/\(name)")
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String
    }

    static func installedFolder(_ name: String, digest: String? = nil, prefix: URL = URL(filePath: "/opt/bru")) -> URL? {
        guard BottlePlan.validName(name) else { return nil }
        let folder: URL
        if let digest {
            guard Catalog.validDigest(digest) else { return nil }
            folder = prefix.appending(path: "pkg/\(name)/\(digest)", directoryHint: .isDirectory)
        } else {
            folder = prefix.appending(path: "opt/\(name)").resolvingSymlinksInPath()
        }
        return (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? folder : nil
    }

    func configFiles(package: String, home: URL = .homeDirectory, xdgConfigHome: String? = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"],
                     bruPrefix: URL = URL(filePath: "/opt/bru")) -> [URL] {
        var seen = Set<URL>()
        let xdg = xdgConfigHome.flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil } ?? home.appending(path: ".config")
        return configPaths.flatMap { location -> [URL] in
            for (prefix, base) in [("~/", home), ("$HOME/", home), ("$XDG_CONFIG_HOME/", xdg), ("$HOMEBREW_PREFIX/", bruPrefix)] {
                if location.hasPrefix(prefix) {
                    return [base.appending(path: String(location.dropFirst(prefix.count)))]
                }
            }
            guard location.hasPrefix("/") else { return [] }
            for prefix in ["/opt/homebrew/", "/usr/local/"] where location.hasPrefix(prefix + "etc/") {
                let relative = String(location.dropFirst(prefix.count))
                return [bruPrefix.appending(path: relative),
                        bruPrefix.appending(path: "opt/\(package)/\(relative)"),
                        URL(filePath: location)]
            }
            return [URL(filePath: location)]
        }
        .map(\.standardizedFileURL)
        .filter { file in
            let target = file.resolvingSymlinksInPath()
            return (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                && seen.insert(target).inserted
        }
    }

    @concurrent static func fetch(_ name: String, isCask: Bool = false, load: @Sendable (URL) async throws -> Data = { url in
        try await download(url, limit: 1_048_576, host: url.host).0
    }) async throws -> Self {
        guard let page = Source.pkgSo.pageURL(for: name) else { throw URLError(.badURL) }
        do {
            return try await Self(data: load(page.appendingPathExtension("json")))
        } catch {
            try Task.checkCancellation()
            let kind = isCask ? "cask" : "formula"
            let endpoint = URL(string: "https://formulae.brew.sh/api/\(kind)/")!.appending(component: name)
            return try await Self(data: load(endpoint.appendingPathExtension("json")), source: isCask ? .homebrewCask : .homebrew)
        }
    }

    @concurrent static func preview(for homepage: URL) async -> CGImage? {
        var components = URLComponents(url: homepage, resolvingAgainstBaseURL: false)
        components?.scheme = "https"
        guard let url = components?.url,
              let (html, page) = try? await download(url, limit: 524_288, allowPartial: true),
              let imageURL = openGraphImage(in: String(decoding: html, as: UTF8.self), relativeTo: page),
              let (data, _) = try? await download(imageURL, limit: 4_194_304),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ] as CFDictionary)
    }

    static func openGraphImage(in html: String, relativeTo page: URL) -> URL? {
        // shortcut: Reads Open Graph tags in the HTML source. Use a full HTML parser if more markup needs support.
        let tags = /(?i)<meta\b(?:[^>"']|"[^"]*"|'[^']*')*>/
        let attributes = /(?i)([a-z][\w:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>]+))/
        for tag in html.matches(of: tags) {
            var values: [String: String] = [:]
            for attribute in tag.0.matches(of: attributes) {
                values[attribute.1.lowercased()] = (attribute.2 ?? attribute.3 ?? attribute.4).map(String.init)
            }
            guard let property = (values["property"] ?? values["name"])?.lowercased(),
                  ["og:image", "og:image:url", "og:image:secure_url"].contains(property),
                  let content = values["content"]?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty,
                  let url = URL(string: content.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: page)?.absoluteURL,
                  url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { continue }
            return url
        }
        return nil
    }

    static func webURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), let scheme = url.scheme, ["https", "http"].contains(scheme),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func download(_ url: URL, limit: Int, host: String? = nil, allowPartial: Bool = false) async throws -> (Data, URL) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10; configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        if (response as? HTTPURLResponse)?.statusCode == 404 { throw URLError(.fileDoesNotExist) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, let final = response.url, final.scheme == "https",
              host.map({ final.host == $0 }) ?? true,
              allowPartial || response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            if data.count == limit {
                if allowPartial { break }
                throw URLError(.dataLengthExceedsMaximum)
            }
            data.append(byte)
        }
        return (data, final)
    }
}
