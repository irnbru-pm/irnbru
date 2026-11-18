import Foundation
import IrnBruInstallation

actor ToolDownload {
    static let shared = ToolDownload()
    private let cache: URL
    init(cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dev.mxcl.irnbru/downloads")) { self.cache = cache }

    func fetch(aws: Bool, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Data {
        let name = aws ? "AWS CLI" : "GitHub CLI"
        let digest = aws ? AWSCatalog.packageDigest : Catalog.current.digest
        let limit = aws ? 128 * 1024 * 1024 : Catalog.current.size
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = cache.appendingPathComponent(digest)
        func verified(_ url: URL) throws -> Data {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= limit else { throw InstallError.message("Tool download exceeds its reviewed size.") }
            let data = try Data(contentsOf: url)
            if aws { try AWSCatalog.validatePackage(data) }
            else {
                try Catalog.current.validate(data, requestedDigest: digest)
                try Catalog.verifySignature(at: url)
            }
            return data
        }
        if let cached = try? verified(destination) {
            progress("Using verified cached \(name)…")
            return cached
        }
        let url = URL(string: aws ? "https://awscli.amazonaws.com/AWSCLIV2-\(AWSCatalog.version).pkg" : Catalog.downloadURL)!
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
