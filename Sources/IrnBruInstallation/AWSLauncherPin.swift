// A clean checkout uses the reviewed launcher pin until a signed launcher is prepared.
private protocol ReviewedAWSLauncherPin {}
enum AWSLauncherPin: ReviewedAWSLauncherPin {}

extension ReviewedAWSLauncherPin {
    static var digest: String { "a5ee052f6bb8dd87b881984918d57d48599c2c1faf69438ea5903e42b9a19ba1" }
    static var version: Int { 1 }
    static var size: Int { 6375840 }
}

extension AWSCatalog {
    public static let launcherDigest = AWSLauncherPin.digest
    public static let launcherVersion = AWSLauncherPin.version
    public static let launcherSize = AWSLauncherPin.size
}
