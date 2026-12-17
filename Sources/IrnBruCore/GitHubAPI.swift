import Foundation

package enum GitHubAPI {
    // The app and login item share a short version, but have different build numbers.
    package static func acceptsPrereleases(version: String? = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleShortVersionString") as? String) -> Bool {
        version?.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+-rc\.[1-9][0-9]*/) != nil
    }

    // AppUpdater accepts a session configuration and keeps the session alive across checks.
    package static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses?.insert(GitHubAPIProtocol.self, at: 0)
        return configuration
    }
}

class GitHubAPIProtocol: URLProtocol, @unchecked Sendable {
    class var enabled: Bool { AppPreferences.useGitHubCLI }
    class var command: String { InstallationIdentity.command }

    // URLSession serializes startLoading and stopLoading for a protocol instance.
    private var loading: Task<Void, Never>?
    private let process = Process()
    private static let maximumBytes = 10 * 1024 * 1024

    override class func canInit(with request: URLRequest) -> Bool {
        endpoint(for: request) != nil && enabled &&
            FileManager.default.isExecutableFile(atPath: command)
    }

    static func endpoint(for request: URLRequest) -> String? {
        guard request.httpMethod == "GET", let url = request.url,
              url.scheme == "https", url.host == "api.github.com", url.port == nil,
              url.user == nil, url.password == nil,
              url.path.hasPrefix("/repos/irnbru-pm/irnbru/") else { return nil }
        return url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let endpoint = Self.endpoint(for: request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        loading = Task.detached {
            do {
                let (data, response): (Data, URLResponse)
                if let result = try await self.fetch(endpoint, url: url) {
                    (data, response) = result
                } else {
                    // No HTTP response (e.g. signed out). Use a plain session to avoid recursion.
                    try Task.checkCancellation()
                    let session = URLSession(configuration: .ephemeral)
                    defer { session.finishTasksAndInvalidate() }
                    let (bytes, http) = try await session.bytes(for: self.request)
                    var body = Data()
                    for try await byte in bytes {
                        guard body.count < Self.maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
                        body.append(byte)
                    }
                    (data, response) = (body, http)
                }
                try Task.checkCancellation()
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                if !Task.isCancelled { self.client?.urlProtocol(self, didFailWithError: error) }
            }
        }
    }

    override func stopLoading() {
        loading?.cancel()
        if process.isRunning { process.terminate() }
    }

    private func fetch(_ endpoint: String, url: URL) async throws -> (Data, HTTPURLResponse)? {
        // Let the managed CLI select the github.com account and handle credential approval.
        // Never inherit a token, custom host, or config directory from the launching shell.
        process.executableURL = URL(filePath: Self.command)
        process.arguments = ["api", "--hostname", "github.com", "--include", endpoint]
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin",
                               "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1"]
        process.currentDirectoryURL = URL(filePath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        do { try process.run() } catch { return nil }
        defer { if process.isRunning { process.terminate() } }
        try Task.checkCancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + request.timeoutInterval) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        // Keep blocking pipe reads and waitUntilExit off the cooperative executor.
        let data = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [process] in
                continuation.resume(with: Result {
                    var data = Data()
                    while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                        guard data.count + chunk.count <= Self.maximumBytes + 65536 else {
                            throw URLError(.dataLengthExceedsMaximum)
                        }
                        data.append(chunk)
                    }
                    process.waitUntilExit()
                    return data
                })
            }
        }
        // gh also exits nonzero for HTTP errors. Preserve those (especially tag 404s)
        // instead of spending anonymous quota on the same request.
        guard !data.isEmpty else { return nil }
        guard let result = Self.parse(data, url: url),
              process.terminationStatus == 0 || result.1.statusCode >= 400 else {
            throw URLError(.badServerResponse)
        }
        return result
    }

    static func parse(_ data: Data, url: URL) -> (Data, HTTPURLResponse)? {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)) ?? data.range(of: Data("\n\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<separator.lowerBound], as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let status = lines.first?.split(separator: " "), status.count >= 2,
              status[0].hasPrefix("HTTP/"), let code = Int(status[1]) else { return nil }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: String(status[0]), headerFields: headers) else { return nil }
        return (data.subdata(in: separator.upperBound..<data.endIndex), response)
    }
}
