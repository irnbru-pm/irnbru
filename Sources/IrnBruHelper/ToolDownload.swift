import Foundation
import IrnBruInstallation
import IrnBruCore

extension AWSCatalog {
    static func current() async throws -> Self {
        try await Self(cms: ReviewedCatalogCache.shared.snapshot())
    }
}

extension ManagedPackage {
    func validateReview(_ reviewed: Catalog) async throws {
        if self == .aws {
            guard try await AWSCatalog.current().candidate == reviewed else {
                throw InstallError.message("AWS release changed. Review it again.")
            }
        } else { try validate(reviewed) }
    }
}

enum ToolArtifact {
    case github, aws, bundle(SignedCLIPackage)

    init?(package: ManagedPackage) {
        self.init(operation: package == .gh ? "install" : package.rawValue + "-install")
    }

    init?(operation: String) {
        if operation == "install" || operation == "update" { self = .github; return }
        let parts = operation.split(separator: "-")
        guard parts.count == 2, ["install", "update"].contains(parts[1]) else { return nil }
        if parts[0] == "aws" { self = .aws }
        else if let package = SignedCLIPackage(rawValue: String(parts[0])) { self = .bundle(package) }
        else { return nil }
    }

    var isotope: ManagedPackage? {
        switch self {
        case .github: .gh
        case .aws: nil
        case .bundle(let package): ManagedPackage(rawValue: package.rawValue)
        }
    }

    var name: String {
        switch self { case .github: "GitHub CLI"; case .aws: "AWS CLI"; case .bundle(let package): package.rawValue }
    }

    func download(aws: AWSCatalog? = nil) throws -> (url: String, digest: String, limit: Int) {
        switch self {
        case .github: return (Catalog.downloadURL, Catalog.current.digest, Catalog.current.size)
        case .aws:
            guard let aws else { throw InstallError.message("Missing signed AWS release.") }
            return ("https://awscli.amazonaws.com/AWSCLIV2-\(aws.version).pkg", aws.packageDigest, 128 * 1024 * 1024)
        case .bundle(let package): return (package.release.url, package.catalog.digest, package.catalog.size)
        }
    }
}

actor ToolDownload {
    static let shared = ToolDownload()
    private let cache: URL
    init(cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.mxcl.irnbru/downloads")) { self.cache = cache }

    func fetch(_ artifact: ToolArtifact, reviewed: Catalog? = nil, aws: AWSCatalog? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Data {
        let name = artifact.name
        if let tool = artifact.isotope, let reviewed { try tool.validate(reviewed) }
        let address: String, digest: String, limit: Int
        if case .aws = artifact {
            guard let aws, reviewed == aws.candidate else { throw InstallError.message("Missing signed AWS review.") }
            (address, digest, limit) = try artifact.download(aws: aws)
        } else if let reviewed, let isotope = reviewed.isotope {
            (address, digest, limit) = (isotope.url, reviewed.digest, reviewed.size)
        } else { (address, digest, limit) = try artifact.download() }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = cache.appendingPathComponent(digest)
        func verified(_ url: URL) throws -> Data {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= limit else { throw InstallError.message("Tool download exceeds its reviewed size.") }
            let data = try Data(contentsOf: url)
            switch artifact {
            case .aws:
                guard let aws else { throw InstallError.message("Missing signed AWS release.") }
                try aws.validatePackage(data)
            case .bundle(let package): try (reviewed ?? package.catalog).validate(data, requestedDigest: digest)
            case .github:
                try (reviewed ?? Catalog.current).validate(data, requestedDigest: digest)
                try Catalog.verifySignature(at: url)
            }
            return data
        }
        if let cached = try? verified(destination) {
            progress("Using verified cached \(name)…")
            return cached
        }
        let url = URL(string: address)!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        let delegate = ToolDownloadDelegate(limit: limit, name: name, progress: progress)
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        progress("Downloading \(name)…")
        do {
            let (temporary, response) = try await session.download(from: url, delegate: delegate)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw InstallError.message("The download server did not return a package.")
            }
            progress("Verifying \(name)…")
            let data = try verified(temporary)
            try data.write(to: destination, options: .atomic)
            return data
        } catch {
            throw InstallError.message("Could not download \(name): \(error.localizedDescription) Retry installation when connected to the internet.")
        }
    }
}

final class ToolDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let limit: Int
    let name: String
    let progress: @Sendable (String) -> Void
    init(limit: Int, name: String, progress: @escaping @Sendable (String) -> Void) {
        self.limit = limit; self.name = name; self.progress = progress
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= limit, totalBytesExpectedToWrite <= limit else { downloadTask.cancel(); return }
        let received = ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)
        progress("Downloading \(name) · \(received)…")
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}
