import CryptoKit
import Compression
import Foundation
import Security

/// The helper and the isolated worker authenticate the same encapsulated bytes.
public struct ReviewedCatalog: Sendable {
    public static let limit = 2 * 1024 * 1024
    public let cms: Data
    public let issued: Int
    public let expires: Int
    public let payload: Data

    public enum Failure: String, LocalizedError {
        case signature = "Invalid IrnBru catalog signature or signing identity."
        case format = "Malformed IrnBru catalog."
        case expired = "The signed IrnBru catalog has expired or is dated in the future. Check your clock and reconnect to refresh it."
        case rollback = "The reviewed IrnBru catalog moved backwards."
        public var errorDescription: String? { rawValue }
    }

    public init(_ cms: Data, now: Date = Date()) throws {
        var decoder: CMSDecoder?
        var count = 0
        var status = CMSSignerStatus.unsigned
        var trust: SecTrust?
        var body: CFData?
        guard !cms.isEmpty, cms.count <= Self.limit,
              CMSDecoderCreate(&decoder) == errSecSuccess, let decoder,
              cms.withUnsafeBytes({ CMSDecoderUpdateMessage(decoder, $0.baseAddress!, $0.count) }) == errSecSuccess,
              CMSDecoderFinalizeMessage(decoder) == errSecSuccess,
              CMSDecoderGetNumSigners(decoder, &count) == errSecSuccess, count == 1,
              let policy = SecPolicyCreateWithProperties(kSecPolicyAppleCodeSigning, nil),
              CMSDecoderCopySignerStatus(decoder, 0, policy, true, &status, &trust, nil) == errSecSuccess,
              status == .valid, let trust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count == 3,
              Self.isDeveloperID(chain),
              CMSDecoderCopyContent(decoder, &body) == errSecSuccess, let body else { throw Failure.signature }
        let payload = body as Data
        guard payload.count <= Self.limit,
              let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["format"] as? String == "dev.mxcl.irnbru.core-pins.v1",
              let issued = object["issued"] as? Int, let expires = object["expires"] as? Int,
              let pins = object["pins"] as? [String: [String: Any]], !pins.isEmpty,
              pins.allSatisfy({ $1["name"] as? String == $0 && $1["tap"] as? String == "homebrew/core" })
        else { throw Failure.format }
        guard issued > 0, expires > issued, expires - issued <= 31 * 86400 else { throw Failure.expired }
        self.cms = cms
        self.payload = payload
        self.issued = issued
        self.expires = expires
        try checkValidity(at: now)
    }

    func checkValidity(at now: Date) throws {
        guard issued <= Int(now.timeIntervalSince1970) + 300,
              expires > Int(now.timeIntervalSince1970) else { throw Failure.expired }
    }

    // Keep the complete vendor tree in the signed snapshot without making
    // every core query transfer megabytes of repeated JSON keys and paths.
    public func awsManifest() throws -> Data {
        struct Envelope: Decodable { let awsManifestDeflate: Data }
        let bytes = try JSONDecoder().decode(Envelope.self, from: payload).awsManifestDeflate
        guard !bytes.isEmpty else { throw Failure.format }
        var output = Data(count: 4 * 1024 * 1024 + 1)
        let count = output.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
            bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                compression_decode_buffer(dest.bindMemory(to: UInt8.self).baseAddress!, dest.count,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard count > 0, count < output.count else { throw Failure.format }
        output.count = count
        return output
    }

    private static func isDeveloperID(_ chain: [SecCertificate]) -> Bool {
        // A locally trusted CA must not be able to mint a matching common name.
        let root = SHA256.hash(data: SecCertificateCopyData(chain[2]) as Data)
            .map { String(format: "%02x", $0) }.joined()
        var name: CFString?
        return ["b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024",
                "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179"].contains(root)
            && SecCertificateCopyCommonName(chain[0], &name) == errSecSuccess
            && name as String? == "Developer ID Application: Max Howell (ZU76A67LGU)"
    }
}
