import Testing
@testable import IrnBruAuthorization

// Command fixtures from Automic Vault 4.25.3, b5c492d6, MenubarHelper/main.swift.
@Test func automicVaultGitHubCommandFixtures() throws {
    let disclosures: [[String]] = [
        ["auth", "git-credential", "get"],
        ["auth", "git-credential", "--", "get"],
        ["auth", "git-credential", "get", "--help=false"],
        ["auth", "git-credential", "store"],
        ["auth", "git-credential", "erase"],
        ["auth", "git-credential", "future-operation"],
        ["auth", "token"],
        ["auth", "status", "--show-token"],
        ["auth", "status", "--show-token=true"],
        ["auth", "status", "--show-token=1"],
    ]
    for args in disclosures {
        #expect(ghRequestClassification(args) == .secretDump)
    }
    let unknown: [[String]] = [
        [], ["--"], ["-R"], ["--hostname"],
        ["credential-alias"], ["auth", "credential-alias"],
        ["repo", "credential-alias"], ["search", "credential-alias"],
        ["AUTH", "token"], ["REPO", "view"], ["repo", "VIEW"],
        ["--help=false", "auth", "git-credential", "get"],
        ["auth", "--help=false", "git-credential", "get"],
        ["auth", "--help=false", "token"],
        ["auth", "--show-token", "status"],
        ["--", "auth", "git-credential", "get"],
        ["--future-option", "auth", "token"],
        ["repo", "future-command"],
    ]
    for args in unknown {
        #expect(ghRequestClassification(args) == .unknown)
    }
    let writes: [[String]] = [
        ["issue", "create"], ["pr", "merge"], ["release", "create"],
        ["repo", "fork"], ["workflow", "run"], ["secret", "set"],
        ["project", "item-add"], ["codespace", "create"],
        ["api", "--method", "POST", "repos/owner/repo/dispatches"],
    ]
    for args in writes {
        #expect(ghRequestClassification(args) == .mutating)
    }
    let allowed: [[String]] = [
        ["auth", "status"],
        ["status"],
        ["browse"],
        ["search", "prs", "foo"],
        ["repo", "view"],
        ["repo", "list"],
        ["repo", "ls"],
        ["issue", "view", "1"],
        ["issue", "list"],
        ["issue", "status"],
        ["pr", "view"],
        ["pr", "list"],
        ["pr", "status"],
        ["pr", "checks"],
        ["pr", "diff"],
        ["run", "view"],
        ["run", "list"],
        ["workflow", "view"],
        ["workflow", "list"],
        ["release", "view"],
        ["release", "list"],
        ["gist", "view"],
        ["gist", "list"],
        ["cache", "list"],
        ["secret", "list"],
        ["variable", "list"],
        ["ruleset", "view"],
        ["ruleset", "list"],
        ["rs", "view"],
        ["rs", "list"],
        ["rs", "ls"],
        ["attestation", "verify"],
        ["attestation", "trusted-root"],
        ["at", "verify"],
        ["at", "trusted-root"],
        ["agent-task", "view"],
        ["agent-task", "list"],
        ["agent", "view"],
        ["agents", "list"],
        ["agent-tasks", "list"],
        ["org", "list"],
        ["label", "list"],
        ["gpg-key", "list"],
        ["ssh-key", "list"],
        ["-R", "owner/repo", "pr", "view"],
        ["--hostname=github.example.com", "repo", "view"],
        ["api", "repos/owner/repo"],
        ["api", "--method", "GET", "repos/owner/repo"],
        ["api", "-XGET", "-H", "Accept: application/vnd.github+json", "repos/owner/repo/releases/latest"],
        ["api", "--method=GET", "-f", "per_page=1", "search/issues"],
        ["api", "--paginate", "repos/owner/repo/actions/runs", "--jq", ".workflow_runs[].id"],
        ["api", "graphql", "-f", "query=query { viewer { login } }"],
        ["api", "graphql", "-fquery={ viewer { login } }"],
        [
            "api", "graphql",
            "-f", "query=query($owner: String!, $repo: String!, $number: Int!) { repository(owner: $owner, name: $repo) { pullRequest(number: $number) { body bodyHTML } } }",
            "-f", "owner=automic-vault",
            "-f", "repo=automic-vault",
            "-F", "number=49",
            "--hostname", "github.com",
        ],
        ["api", "graphql", "-f", "query=query Read { viewer { login } } mutation Write { addStar(input: {}) { clientMutationId } }", "-f", "operationName=Read"],
    ]
    for args in allowed {
        #expect(ghRequestClassification(args) == .readOnly)
    }
    let localWrites: [[String]] = [
        ["repo", "clone", "owner/repo"],
        ["pr", "checkout", "123"],
        ["gist", "clone", "0123456789abcdef"],
        ["run", "download", "123456"],
        ["release", "download", "v1.0.0"],
        ["attestation", "download", "owner/repo"],
        ["at", "download", "owner/repo"],
        ["-R", "owner/repo", "repo", "clone"],
    ]
    for args in localWrites {
        #expect(ghRequestClassification(args) == .localWrite)
    }
    let denied: [[String]] = [
        ["api"],
        ["api", "--method", "POST", "repos/owner/repo/dispatches"],
        ["api", "-X", "DELETE", "repos/owner/repo"],
        ["api", "-f", "name=value", "repos/owner/repo"],
        ["api", "--input", "body.json", "repos/owner/repo"],
        ["api", "graphql"],
        ["api", "graphql", "-f", "query=mutation { addStar(input: {}) { clientMutationId } }"],
        ["api", "graphql", "-f", "query=subscription { viewer { login } }"],
        ["api", "graphql", "-f", "query=query Read { viewer { login } } mutation Write { addStar(input: {}) { clientMutationId } }"],
        ["api", "graphql", "-f", "query=query Read { viewer { login } } mutation Write { addStar(input: {}) { clientMutationId } }", "-f", "operationName=Write"],
        ["api", "graphql", "-F", "query=@query.graphql"],
        ["api", "graphql", "-f", "query={ viewer { login } }", "-F", "secret=@/etc/passwd"],
        ["api", "graphql", "-f", "query={ viewer { login } }", "-f", "query={ viewer { name } }"],
        ["api", "graphql", "--input", "body.json"],
        ["auth", "token"],
        ["auth", "status", "--show-token"],
        ["alias", "set", "x", "repo view"],
        ["extension", "install", "owner/gh-ext"],
        ["config", "set", "editor", "vim"],
        ["skill", "install", "foo"],
        ["repo", "delete", "owner/name"],
        ["issue", "create"],
        ["pr", "merge"],
        ["run", "rerun"],
        ["workflow", "enable"],
        ["release", "create"],
        ["unknown", "view"],
        ["--unknown", "repo", "view"],
    ]
    for args in denied {
        #expect(!SecretGateProtection.readOnlyAndLocalWrites.allows(ghRequestClassification(args)))
    }
}

@Test func automicVaultAWSCommandFixtures() throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    let allowed: [[String]] = [
        ["--version"],
        ["s3", "ls"],
        ["--profile", "dev", "s3", "ls"],
        ["--region=us-east-1", "ec2", "describe-instances"],
        ["ec2", "describe-vpcs", "--filters", "Name=is-default,Values=true"],
        ["iam", "list-users"],
        ["s3api", "list-objects-v2"],
        ["s3api", "head-object"],
        ["sts", "get-caller-identity"],
        ["cloudfront", "get-distribution", "--id", "example"],
        ["dynamodb", "get-item", "--table-name", "example", "--key", "{}"],
        ["dynamodb", "query", "--table-name", "example"],
        ["help"],
    ]
    for args in allowed {
        if args == ["iam", "list-users"] {
            #expect(AWSInvocation.classification(args, chain: chain) == .secretDump)
        } else if args == ["help"] || args == ["--version"] {
            #expect(AWSInvocation.isMetadata(args))
        } else {
            #expect(AWSInvocation.classification(args, chain: chain) == .readOnly)
        }
    }
    let denied: [[String]] = [
        ["s3", "rm", "s3://bucket/key"],
        ["s3", "cp", "file", "s3://bucket/key"],
        ["ec2", "start-instances"],
        ["lambda", "invoke"],
        ["sts", "get-session-token"],
        ["ecr", "get-login-password"],
        ["secretsmanager", "get-secret-value"],
        ["ssm", "get-parameter", "--with-decryption"],
        ["configure", "get", "aws_secret_access_key"],
        ["cloudfront", "future-get-operation"],
        ["--unknown", "s3", "ls"],
        [],
    ]
    for args in denied {
        #expect(!SecretGateProtection.readOnly.allows(AWSInvocation.classification(args, chain: chain)))
    }
}
