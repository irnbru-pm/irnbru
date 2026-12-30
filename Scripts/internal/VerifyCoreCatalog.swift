import Foundation

@main struct VerifyCoreCatalog {
    static func main() {
        do {
            let cms = FileHandle.standardInput.readDataToEndOfFile()
            let catalog = try ReviewedCatalog(cms)
            let source = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let expected = try JSONSerialization.jsonObject(with: source) as? NSDictionary
            let envelope = try JSONSerialization.jsonObject(with: catalog.payload) as? NSDictionary
            guard let pins = expected?["pins"] as? NSDictionary,
                  pins == envelope?["pins"] as? NSDictionary,
                  expected?["vendors"] as? NSDictionary == envelope?["vendors"] as? NSDictionary,
                  expected?["awsManifest"] as? String == envelope?["awsManifest"] as? String,
                  expected?["caCertificates"] as? NSDictionary == envelope?["caCertificates"] as? NSDictionary else {
                throw VerificationFailure("Signed catalog differs from pins.json.")
            }
            let expiry = Date(timeIntervalSince1970: Double(catalog.expires))
            guard expiry.timeIntervalSinceNow > 7 * 86400 else {
                throw VerificationFailure("Signed catalog expires within a week. Review and re-sign it.")
            }
            print("Verified \(pins.count) Homebrew pins through \(expiry.ISO8601Format()).")
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private struct VerificationFailure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
