// Exercise the actual committed signature without requiring a key or network.
import Foundation

@main struct CatalogSignerTests {
    static func main() throws {
        let directory = URL(fileURLWithPath: "Native/bru/preparation/core-post-install")
        let cms = try Data(contentsOf: directory.appendingPathComponent("pins.cms"))
        let previous = try ReviewedCatalog(cms)
        let issued = Date(timeIntervalSince1970: Double(previous.issued))
        let expires = Date(timeIntervalSince1970: Double(previous.expires))
        let renewal = expires.addingTimeInterval(-7 * 86400)
        let fields = FileHandle.standardInput.readDataToEndOfFile()
        let candidate = try CatalogCandidate(fields)
        let body = try candidate.payload(issued: previous.issued)
        let decoded = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        precondition(decoded["format"] as? String == "dev.mxcl.irnbru.core-pins.v1")
        precondition(decoded["issued"] as? Int == previous.issued)
        precondition(decoded["expires"] as? Int == previous.issued + 30 * 86400)
        let early = try candidate.reviewText(previous: cms, now: issued)
        let automatic = try candidate.reviewText(previous: cms, now: renewal)
        let expired = try candidate.reviewText(previous: cms, now: expires)
        precondition(early != nil && automatic == nil && expired != nil)
        let launchedEarly = try candidate.reviewText(previous: cms, now: issued, verifiedChatGPT: true)
        let launchedExpired = try candidate.reviewText(previous: cms, now: expires, verifiedChatGPT: true)
        precondition(launchedEarly == nil && launchedExpired != nil)
        for verified in [false, true] {
            do {
                _ = try candidate.reviewText(previous: Data("invalid".utf8), now: renewal, verifiedChatGPT: verified)
                fatalError("Accepted unauthenticated prior catalog")
            } catch ReviewedCatalog.Failure.signature {}
        }

        let original = try JSONSerialization.jsonObject(with: fields) as! CatalogCandidate.Object
        func parse(_ value: CatalogCandidate.Object) throws -> CatalogCandidate {
            try CatalogCandidate(JSONSerialization.data(withJSONObject: value))
        }
        func reject(_ key: String, _ value: Any) throws {
            var changed = original
            changed[key] = value
            do {
                _ = try parse(changed)
                fatalError("Accepted invalid field \\(key)")
            } catch is SignerError {}
        }
        try reject("issued", 1)
        try reject("expires", 1)
        try reject("format", "another.format")
        try reject("message", "not a catalog")
        try reject("pins", [:] as CatalogCandidate.Object)
        try reject("awsManifestDeflate", "invalid")
        try reject("vendors", ["arbitrary": [:] as CatalogCandidate.Object])
        try reject("fontconfig", candidate.pins["ruby"]!)
        try reject("caCertificates", candidate.pins["ruby"]!)
        var pins = candidate.pins
        pins["ruby"]!["tap"] = "unreviewed/tap"
        try reject("pins", pins)
        pins = candidate.pins
        pins["ruby"]!["bottle"] = candidate.pins["fontconfig"]!["bottle"]
        try reject("pins", pins)
        pins = candidate.pins
        pins["ruby"]!["revision"] = 999
        var changed = original
        changed["pins"] = pins
        let review = try parse(changed).reviewText(previous: cms, now: renewal)
        precondition(review?.contains("Updated ruby (revision)") == true)
        let unattended = try parse(changed).reviewText(previous: cms, now: renewal, verifiedChatGPT: true)
        precondition(unattended == nil)
        changed = original
        changed["fontconfig"] = candidate.pins["fontconfig"]
        let replacement = try parse(changed).reviewText(previous: cms, now: renewal)
        precondition(replacement?.contains("fontconfig replacement") == true)
        print("Catalog signer input validation and review policy passed.")
    }
}
