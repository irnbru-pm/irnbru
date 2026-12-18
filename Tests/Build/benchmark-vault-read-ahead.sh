#!/bin/bash
# Compare Vault's bounded I/O hint with identical strict checks on a local app.
set -euo pipefail
vault=${1:?Path to a Vault git checkout}
app=${2:?Path to a signed app bundle}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git -C "$vault" show d8e7bb718d419ec88c2e2cd77ffd781afe2d3168:src/menu-helper/Sources/MenubarHelperCore/AppBundleValidation.swift > "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'

let bundleURL = URL(fileURLWithPath: CommandLine.arguments[1])
let executable = Bundle(url: bundleURL)!.executableURL!
let size = try executable.resourceValues(forKeys: [.fileSizeKey]).fileSize!
precondition((16 << 20 ... 512 << 20).contains(size))
print("size=\(size) targeted=\(targetedAppResourceValidationAvailable)")
var times = [[Double](), [Double]()]
for pair in 0..<22 {
    for mode in (pair.isMultiple(of: 2) ? [0, 1] : [1, 0]) {
        let duration = try autoreleasepool { () throws -> Double in
            var code: SecStaticCode?
            precondition(SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess)
            guard let code else { throw CocoaError(.fileReadUnknown) }
            let start = DispatchTime.now().uptimeNanoseconds
            if mode == 1 { adviseExecutableRead(executable) }
            let result = validateAppBundleResource(code, resourceURL: executable)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            precondition(result == errSecSuccess, "Validation failed: \(result)")
            return Double(elapsed) / 1e6
        }
        if pair >= 2 { times[mode].append(duration) }
    }
}
for mode in 0...1 {
    let samples = times[mode].sorted()
    print("hint=\(mode) median_ms=\((samples[9] + samples[10]) / 2) p95_ms=\(samples[18])")
}
SWIFT
xcrun swiftc -O "$tmp/main.swift" -o "$tmp/measure"
"$tmp/measure" "$app"
