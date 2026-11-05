import Testing
@testable import AV5Authorization

@Test func awsSelectionAndClassificationPreserveGateBoundaries() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    #expect(try AWSInvocation.profile(["--profile", "dev", "--profile=prod"], environment: ["AWS_PROFILE": "ignored"]) == "prod")
    #expect(throws: AWSCredentialError.self) { try AWSInvocation.profile(["--profile"], environment: [:]) }
    #expect(throws: AWSCredentialError.self) { try AWSInvocation.profile([], environment: ["AWS_PROFILE": "default\ncredential_process=evil"]) }
    #expect(AWSInvocation.classification(["--region", "us-west-2", "ec2", "describe-instances"], chain: chain) == .readOnly)
    #expect(AWSInvocation.classification(["s3", "rm", "s3://bucket/key"], chain: chain) == .mutating)
    #expect(AWSInvocation.classification(["iam", "list-users"], chain: chain) == .secretDump)
    #expect(AWSInvocation.classification(["--unknown", "ec2", "describe-instances"], chain: chain) == .unknown)
    #expect(AWSInvocation.classification(["configure", "export-credentials"], chain: chain) == .secretDump)
    #expect(AWSInvocation.longLived(["iam", "list-users"], chain: chain))
    #expect(!AWSInvocation.longLived(["sts", "get-caller-identity"], chain: chain))
    #expect(AWSInvocation.isMetadata(["s3", "ls", "help"]))
    #expect(!AWSInvocation.isMetadata(["s3", "ls", "help", "--endpoint-url=evil"]))
}
