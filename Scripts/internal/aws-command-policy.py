#!/usr/bin/env python3
"""Generate read selectors and write rules from a manifest-pinned AWS vendor tree."""
import argparse
import hashlib
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[2]
policy_dir = root / "Sources/IrnBruAuthorization"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("vendor", type=Path, help="directory containing awscli/botocore/data")
args = parser.parse_args()
manifest = json.loads((root / "Isotopes/aws/manifest.json").read_text())
catalog = (policy_dir / "AWSReadOnlyCommandPolicy.swift").read_text()
reads = {
    service: set(re.findall(r'"([^"]+)"', operations))
    for service, operations in re.findall(r'^    "([^"]+)": \[(.*?)^    \]', catalog, re.M | re.S)
}


def cli_name(member):
    words = re.sub(r"([A-Z]+)([A-Z][a-z])", r"\1-\2", member)
    return re.sub(r"([a-z0-9])([A-Z])", r"\1-\2", words).lower()


# Select positive write families at generation time. A missing read rule does
# not imply a write: many of the omitted operations return credentials or data.
write_verbs = set("""
    add associate attach authorize cancel copy create delete deregister detach disable
    disassociate enable import modify move publish put reboot register remove
    rename replace restore revoke run send set start stop tag terminate untag update
""".split())
sensitive_name = re.compile(
    r"(?:^|-)(?:credentials?|passwords?|secrets?|tokens?|access-keys?|key-pairs?|"
    r"activation-code|authentication-profile|private-keys?|signing-certificates?|api-keys?|sessions?|login|auth|presigned|sign-in)(?:-|$)"
)
reserved = set("""
    debug endpoint-url no-verify-ssl no-sign-request ca-bundle cli-input-json cli-input-yaml
    cli-auto-prompt cli-binary-format cli-read-timeout cli-connect-timeout generate-cli-skeleton
""".split())


def sensitive(shapes, field, seen):
    shape = shapes[field["shape"]]
    if field.get("sensitive") or shape.get("sensitive") or shape.get("streaming"):
        return True
    if field["shape"] in seen:
        return False
    seen.add(field["shape"])
    for name, child in shape.get("members", {}).items():
        # A queue URL is a resource identifier. Other URLs can be signed.
        option = cli_name(name)
        if (sensitive_name.search(option) or (option.endswith("url") and option != "queue-url")
                or sensitive(shapes, child, seen)):
            return True
    return any(sensitive(shapes, shape[key], seen) for key in ("member", "key", "value") if key in shape)


def write_rule(service, command, operation, shapes):
    # Execute APIs include arbitrary SQL and queries. Keep the reviewed
    # CloudFormation operation without accepting the whole verb family.
    change_set = (service, command) == ("cloudformation", "execute-change-set")
    # These return the same Run/Job records as the reviewed GetRun/GetJob
    # reads. Do not extend this exception to operations issuing upload URLs.
    if service == "devicefarm" and command in {"schedule-run", "stop-run", "stop-job"}:
        record = "job" if command == "stop-job" else "run"
        members = shapes[operation["output"]["shape"]]["members"]
        if list(members) != [record] or members[record]["shape"] != record.title():
            raise ValueError(f"review changed Device Farm response: {command}")
    elif (service in {"iam", "sts", "sso", "sso-oidc", "signin"}
            or (not change_set and command.split("-")[0] not in write_verbs)
            or command in reads.get(service, ()) or operation.get("readonly")
            or operation.get("http", {}).get("method") in {"GET", "HEAD"}
            or sensitive_name.search(command) or command.endswith("-url")
            or ("output" in operation and sensitive(shapes, operation["output"], set()))):
        return None
    values, flags = [], []
    if "input" in operation:
        shape = shapes[operation["input"]["shape"]]
        if shape.get("sensitive"):
            return None
        for member, field in sorted(shape.get("members", {}).items()):
            option = cli_name(member)
            target = shapes[field["shape"]]
            if (option in reserved or "no-" + option in reserved or sensitive_name.search(option)
                    or target["type"] == "blob" or sensitive(shapes, field, set())):
                continue
            if target["type"] == "boolean":
                flags.extend([option, "no-" + option])
            else:
                values.append(option)
    return " ".join([command, *values, *(f"+{flag}" for flag in flags)])


# Reviewed Device Farm read inputs. Intersect with each model so a selector
# such as --type is accepted only on commands that actually declare it.
devicefarm_read_inputs = {
    "arn", "app-arn", "project-arn", "session-id", "session-arn",
    "type", "test-type", "test", "configuration", "filters", "status",
    "creation-time-after", "creation-time-before", "end-time-after", "end-time-before",
    "max-result", "max-results", "next-token",
}

models = {}
for entry in sorted(manifest["files"], key=lambda item: item["path"]):
    path = Path(entry["path"])
    if path.name == "service-2.json" and path.parts[:3] == ("awscli", "botocore", "data"):
        service = path.parts[3]
        models["s3api" if service == "s3" else service] = entry

rows = []
writes = {}
history = {}
for service, entry in sorted(models.items()):
    data = (args.vendor / entry["path"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != entry["digest"]:
        raise ValueError(f"model differs from manifest: {entry['path']}")
    model = json.loads(data)
    for name, operation in sorted(model["operations"].items()):
        command = cli_name(name)
        rule = write_rule(service, command, operation, model["shapes"])
        if rule is not None:
            writes.setdefault(service, []).append(rule)
        elif command not in reads.get(service, ()):
            # Names only. History must be able to describe a missing rule
            # without treating the command as authorized.
            fields = model["shapes"][operation["input"]["shape"]]["members"] if "input" in operation else {}
            history.setdefault(service, []).append(" ".join([command, *sorted(map(cli_name, fields))]))
        if command not in reads.get(service, ()) or "input" not in operation:
            continue
        shape = model["shapes"][operation["input"]["shape"]]
        selectors = []
        for member, field in sorted(shape["members"].items()):
            target = model["shapes"][field["shape"]]
            option = cli_name(member)
            if sensitive(model["shapes"], field, set()):
                continue
            required = member in shape.get("required", []) and target["type"] == "string"
            identity = option.rsplit("-", 1)[-1] in {"id", "name", "arn", "identifier"}
            ssm_target = (service, command, option) == ("ssm", "get-connection-status", "target")
            devicefarm_input = service == "devicefarm" and option in devicefarm_read_inputs
            if (required and (identity or ssm_target)) or devicefarm_input:
                selectors.append("--" + option)
        if selectors:
            rows.append(" ".join([service, command, *selectors]))

if "ssm get-connection-status --target" not in rows:
    raise ValueError("missing SSM target rule")
output = """// Generated by Scripts/internal/aws-command-policy.py from the pinned AWS CLI VERSION.
// Each row is limited to a catalogued read and its reviewed selectors and filters.
let awsReadResourceSelectors: [String: Set<String>] = {
    let rows = \"\"\"
ROWS
    \"\"\"
    var result: [String: Set<String>] = [:]
    for row in rows.split(separator: "\\n") {
        let words = row.split(separator: " ")
        result[words.prefix(2).joined(separator: " ")] = Set(words.dropFirst(2).map(String.init))
    }
    return result
}()
"""
(policy_dir / "AWSReadResourceSelectors.swift").write_text(
    output.replace("VERSION", manifest["version"]).replace("ROWS", "\n".join("    " + row for row in rows))
)

# Keep lookup local to one service. The credential helper is short lived, so
# avoid parsing the entire catalogue on each invocation.
for filename, function, rules_by_service in [
    ("AWSWriteCommandPolicy", "awsWriteRules", writes),
    ("AWSHistoryNames", "awsHistoryNames", history),
]:
    with (policy_dir / f"{filename}.swift").open("w") as out:
        print(f'// Generated by Scripts/internal/aws-command-policy.py from the pinned AWS CLI {manifest["version"]}.', file=out)
        if rules_by_service is history:
            print("// Display only. These names grant no access.", file=out)
        else:
            print("// Each row contains an operation, value options and +prefixed boolean flags.", file=out)
        print(f"func {function}(service: String) -> String {{", file=out)
        print("    switch service {", file=out)
        for service, rules in rules_by_service.items():
            print(f'    case "{service}":', file=out)
            print('        """', file=out)
            for rule in sorted(rules):
                if not re.fullmatch(r"[a-z0-9+ -]+", rule):
                    raise ValueError(rule)
                print("        " + rule, file=out)
            print('        """', file=out)
        print('    default: ""\n    }\n}', file=out)
