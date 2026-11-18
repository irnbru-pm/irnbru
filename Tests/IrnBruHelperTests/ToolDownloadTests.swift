import Foundation
import Synchronization
import Testing
@testable import IrnBruHelper
import IrnBruInstallation

@Test func toolDownloadRejectsInsecureRedirects() {
    let delegate = ToolDownloadDelegate(limit: 10, name: "test", progress: { _ in })
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let url = URL(string: "https://example.com/tool")!
    let task = session.dataTask(with: url)
    let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
    for scheme in ["https", "http", "file"] {
        let result = Mutex<URLRequest?>(nil)
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: URL(string: "\(scheme)://example.com/tool")!)) { request in
            result.withLock { $0 = request }
        }
        #expect(result.withLock { $0 != nil } == (scheme == "https"))
    }
}

@Test func toolDownloadCancelsOversizedResponses() {
    let delegate = ToolDownloadDelegate(limit: 10, name: "test", progress: { _ in })
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    for (written, expected) in [(11, -1), (1, 11)] {
        let task = session.downloadTask(with: URL(string: "https://example.com/tool")!)
        delegate.urlSession(session, downloadTask: task, didWriteData: 1,
                            totalBytesWritten: Int64(written), totalBytesExpectedToWrite: Int64(expected))
        #expect(task.state == .canceling || task.state == .completed)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_TOOL_DOWNLOADS"] == "1"))
func pinnedToolsDownloadAndReuseVerifiedCache() async throws {
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    let downloader = ToolDownload(cache: cache)
    for aws in [false, true] {
        let data = try await downloader.fetch(aws: aws)
        if aws { try AWSCatalog.validatePackage(data) }
        else { try Catalog.current.validate(data, requestedDigest: Catalog.current.digest) }
        let messages = Mutex<[String]>([])
        let cached = try await downloader.fetch(aws: aws) { message in messages.withLock { $0.append(message) } }
        #expect(cached == data)
        #expect(messages.withLock { $0.contains { $0.hasPrefix("Using verified cached") } })
        let digest = aws ? AWSCatalog.packageDigest : Catalog.current.digest
        try Data("corrupt cache".utf8).write(to: cache.appendingPathComponent(digest))
        let repaired = try await downloader.fetch(aws: aws)
        #expect(repaired == data)
    }
}
