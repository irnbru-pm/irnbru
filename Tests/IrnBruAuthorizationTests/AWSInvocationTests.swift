import Testing
@testable import IrnBruAuthorization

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

@Test func credentialFlagsSupportRetainedAWSLaunchers() {
    #expect(AWSInvocation.credentialFlag(irnbru: true) == "--irnbru-credentials")
    #expect(AWSInvocation.credentialFlag(irnbru: false) == "--av5-credentials")
    for flag in ["--irnbru-credentials", "--av5-credentials"] {
        #expect(AWSInvocation.isCredentialRequest([flag]))
        #expect(!AWSInvocation.isCredentialRequest([flag, "extra"]))
    }
    #expect(!AWSInvocation.isCredentialRequest([]))
    #expect(!AWSInvocation.isCredentialRequest(["sts", "get-caller-identity"]))
}

@Test func awsUnknownOperationsAndSensitiveReadsHaveSeparateLevels() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    for args in [["s3", "future"], ["iam", "future"], ["sts", "future"], ["future", "list"],
                 ["ec2", "describe-instances", "--debug"], ["s3", "rm", "--future-flag"],
                 ["ec2", "describe-instances", "--region"], ["--profile", "--debug", "s3", "ls"]] {
        #expect(AWSInvocation.classification(args, chain: chain) == .unknown)
    }
    #expect(AWSInvocation.classification(["secretsmanager", "get-secret-value"], chain: chain) == .secretDump)
    #expect(AWSInvocation.classification(["sts", "assume-role"], chain: chain) == .secretDump)
    #expect(!AWSInvocation.longLived(["sts", "assume-role"], chain: chain))
    #expect(!AWSInvocation.longLived(["iam", "future"], chain: chain))
    #expect(AWSInvocation.classification(["ec2", "stop-instances"], chain: chain) == .mutating)
}

@Test func awsPublicationOperationsUseWriteAccess() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let upload = ["s3", "cp", "scanner.sh", "s3://bucket/scanner.sh"]
    let invalidate = ["cloudfront", "create-invalidation", "--distribution-id", "E123"]
    for args in [
        upload + ["--content-type", "text/x-shellscript; charset=utf-8", "--cache-control", "no-cache"],
        invalidate + ["--paths", "/scanner.tgz", "/scanner.sh", "/install.sh"],
    ] {
        #expect(AWSInvocation.classification(args, chain: chain) == .mutating)
    }
    for args in [
        upload + ["--content-type=file://metadata"],
        invalidate + ["--paths", "/scanner.sh", "fileb://paths"],
        invalidate + ["--paths", "/scanner.sh", "--endpoint-url", "https://example.com"],
        ["s3", "ls", "--cache-control", "no-cache"],
        ["cloudfront", "list-distributions", "--paths", "/scanner.sh"],
    ] {
        #expect(AWSInvocation.classification(args, chain: chain) == .unknown)
    }
}

@Test func awsResourceSelectorsPreserveTheOperationLevel() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    for args in [
        ["rds", "describe-db-log-files", "--db-instance-identifier", "primary"],
        ["accessanalyzer", "get-analyzer", "--analyzer-name", "example"],
        ["ssm", "get-connection-status", "--target", "i-1234567890abcdef0"],
        ["--profile", "work", "ssm", "get-connection-status", "--target=mi-1234567890abcdef0", "--output", "json"],
        ["s3", "ls", "s3://bucket", "--recursive", "--human-readable", "--summarize"],
        ["s3api", "list-objects-v2", "--bucket", "bucket", "--max-keys", "5"],
        ["cloudfront", "get-invalidation", "--distribution-id", "E123", "--id", "I123"],
        ["logs", "describe-log-streams", "--log-group-name", "/app", "--log-stream-name-prefix", "worker"],
    ] {
        #expect(AWSInvocation.classification(args, chain: chain) == .readOnly)
        #expect(AWSInvocation.classification(args + ["--debug"], chain: chain) == .unknown)
    }
    for args in [
        ["ssm", "get-connection-status", "--target=https://example.org/input"],
        ["ssm", "get-connection-status", "--analyzer-name", "example"],
        ["rds", "describe-db-log-files", "--db-instance-identifier", "fileb://id"],
    ] {
        #expect(AWSInvocation.classification(args, chain: chain) == .unknown)
    }
    let sync = ["s3", "sync", "dist", "s3://bucket", "--exclude", "*.map", "--no-progress", "--delete"]
    #expect(AWSInvocation.classification(sync, chain: chain) == .mutating)
    #expect(AWSInvocation.classification(["cloudfront", "get-distribution", "--id", "file://id"], chain: chain) == .unknown)
}

@Test func pinnedAWSSelectorsPreserveEachOperationsGate() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    for (command, selectors) in awsReadResourceSelectors {
        let words = command.split(separator: " ").map(String.init)
        let level = AWSInvocation.classification(words, chain: chain)
        let args = words + selectors.sorted().flatMap { [$0, "example"] }
        #expect(AWSInvocation.classification(args, chain: chain) == level)
        #expect(AWSInvocation.classification(args + ["--debug"], chain: chain) == .unknown)
    }
}
@Test func awsLauncherRelayRequiresMatchingManagedGeneration() {
    let generation = "/opt/bru/pkg/awscli/2.43.6_3"
    let launcher = generation + "/bin/aws"
    let vendor = generation + "/vendor/aws"

    #expect(ProcessExecution.isManagedAWSLauncherPath(launcher, for: vendor))
    #expect(!ProcessExecution.isManagedAWSLauncherPath(launcher, for: "/opt/bru/pkg/awscli/2.43.6_2/vendor/aws"))
    #expect(!ProcessExecution.isManagedAWSLauncherPath(launcher, for: generation + "/vendor/aws_completer"))
    #expect(!ProcessExecution.isManagedAWSLauncherPath(vendor, for: vendor))
    #expect(!ProcessExecution.isManagedAWSLauncherPath("/opt/bru/bin/aws", for: vendor))
    #expect(!ProcessExecution.isManagedAWSLauncherPath("/tmp/IrnBruAWS", for: vendor))
    #expect(!ProcessExecution.isManagedAWSLauncherPath("/opt/bru/pkg/awscli/../bin/aws", for: "/opt/bru/pkg/awscli/../vendor/aws"))
}

@Test func awsDevicePoolWriteUsesOnlyItsOwnOptions() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let create = ["devicefarm", "create-device-pool", "--profile", "work", "--region=us-west-2",
                  "--project-arn", "arn:aws:devicefarm:us-west-2:123456789012:project:example",
                  "--name", "pool", "--rules", #"[{"attribute":"PLATFORM","operator":"EQUALS","value":"\"IOS\""}]"#]
    #expect(AWSInvocation.classification(create, chain: chain) == .mutating)
    #expect(AWSInvocation.diagnosticCommand(create) == "aws devicefarm create-device-pool")
    for extra in [["--clear-max-devices"], ["--bucket", "other"], ["--rules"], ["--rules=file://rules"],
                  ["--rules", "fileb://rules"], ["--debug"], ["--no-verify-ssl"], ["--cli-input-json", "{}"],
                  ["--endpoint-url", "https://example.org"], ["--future-option"]] {
        #expect(AWSInvocation.classification(create + extra, chain: chain) == .unknown)
    }
    for flag in ["--clear-max-devices", "--no-clear-max-devices"] {
        let update = ["devicefarm", "update-device-pool", "--arn=pool", flag, "--rules=[]"]
        #expect(AWSInvocation.classification(update, chain: chain) == .mutating)
    }
}

@Test func awsGeneratedWriteBoundaries() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    for args in [
        ["sqs", "create-queue", "--queue-name", "example", "--attributes", "DelaySeconds=5"],
        ["ec2", "stop-instances", "--instance-ids", "i-example", "--no-hibernate"],
        ["dynamodb", "put-item", "--table-name", "example", "--item", "{}", "--condition-expression", "attribute_not_exists(id)"],
    ] {
        #expect(AWSInvocation.classification(args, chain: chain) == .mutating)
    }
    for args in [
        ["devicefarm", "create-future-pool"], ["devicefarm", "list-device-pools", "--rules=[]"],
        ["ssm", "create-activation"], ["rds-data", "execute-statement"],
        ["ec2", "create-key-pair"], ["sagemaker", "create-presigned-notebook-instance-url"],
        ["cognito-idp", "create-user-pool-client"], ["secretsmanager", "create-secret"],
        ["s3api", "get-object"], ["lambda", "get-function"], ["ssm", "start-session"],
    ] {
        #expect(AWSInvocation.classification(args, chain: chain) == .unknown)
    }
    for args in [["iam", "create-access-key"], ["sts", "assume-role"], ["kms", "generate-data-key"],
                 ["secretsmanager", "get-secret-value"], ["ssm", "get-parameter", "--with-decryption"]] {
        #expect(AWSInvocation.classification(args, chain: chain) == .secretDump)
    }
}

@Test func awsDeviceFarmReadOptions() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    for args in [
        ["list-devices"], ["list-devices", "--arn", "project"],
        ["list-artifacts", "--profile", "work", "--region", "us-west-2",
         "--arn", "arn:aws:devicefarm:us-west-2:123456789012:job:project/run/00002",
         "--type", "FILE", "--query", "artifacts[?name==`Logcat`].url", "--output", "text"],
        ["list-uploads", "--arn", "project", "--type", "IOS_APP"],
        ["list-device-pools", "--arn", "project", "--type", "PRIVATE"],
        ["get-test-grid-session", "--session-arn=session"],
        ["get-device-pool-compatibility", "--device-pool-arn", "pool", "--app-arn", "app"],
        ["list-test-grid-sessions", "--project-arn", "project", "--status", "ACTIVE", "--max-result", "5"],
    ] {
        let command = ["devicefarm"] + args
        #expect(AWSInvocation.classification(command, chain: chain) == .readOnly, "\(args)")
    }
    for args in [
        ["list-projects", "--type", "FILE"], ["get-job", "--session-arn", "session"],
        ["list-artifacts", "--type=file://input"], ["list-artifacts", "--type"],
        ["list-artifacts", "--type", "FILE", "--debug"],
        ["list-artifacts", "--type", "FILE", "--endpoint-url", "https://example.org"],
    ] {
        #expect(AWSInvocation.classification(["devicefarm"] + args, chain: chain) == .unknown)
    }
}

@Test func deviceFarmUploadAndRunAccess() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let globals = ["--profile", "work", "--region", "us-west-2", "--project-arn", "project", "--name", "example"]
    let upload = ["devicefarm", "create-upload"] + globals + ["--type", "ANDROID_APP", "--output", "json"]
    let run = ["devicefarm", "schedule-run"] + globals + ["--app-arn", "app", "--device-pool-arn", "pool",
        "--test", "type=APPIUM_NODE", "--execution-configuration", "jobTimeoutMinutes=10", "--query", "run.arn", "--output", "text"]
    for command in [["devicefarm", "create-upload"], upload] {
        #expect(AWSInvocation.classification(command, chain: chain) == .secretDump)
    }
    for command in [["devicefarm", "schedule-run"], run] {
        #expect(AWSInvocation.classification(command, chain: chain) == .mutating)
    }
    for command in [upload + ["--test", "x"], run + ["--type", "x"], run + ["--test=file://input"], upload + ["--debug"]] {
        #expect(AWSInvocation.classification(command, chain: chain) == .unknown)
    }
}

@Test func awsHistoryShowsOnlyKnownNamesWithoutChangingAccess() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let unknown = ["devicefarm", "create-test-grid-url", "--project-arn=private", "--expires-in-seconds", "123"]
    #expect(AWSInvocation.classification(unknown, chain: chain) == .unknown)
    #expect(AWSInvocation.historySummary(unknown) == "aws devicefarm create-test-grid-url --project-arn --expires-in-seconds")
    let run = ["--profile", "private", "devicefarm", "schedule-run", "--test=private", "--execution-configuration",
               "private", "--private-flag=private", "private", "--query", "private"]
    #expect(AWSInvocation.historySummary(run) == "aws devicefarm schedule-run --profile --test --execution-configuration <unrecognized option> --query")
    #expect(AWSInvocation.historySummary(["devicefarm", "private", "--private", "private"]) == "aws <unrecognized command> <unrecognized option>")
    #expect(AWSInvocation.historySummary(["devicefarm", "list-artifacts", "--arn", "private", "--type=FILE"]) == "aws devicefarm list-artifacts --arn --type")
}
