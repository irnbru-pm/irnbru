"""Build a standalone profile binary without adding instrumentation to shipped code."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
sources = here.parents[2] / 'Sources'
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    target = root / 'Sources/Profile'
    shutil.copytree(sources / 'IrnBruInstallation', target)
    shutil.copytree(sources / 'CProcessInfo', root / 'Sources/CProcessInfo')
    shutil.copy(here / 'main.swift', target)
    (root / 'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "Profile", platforms: [.macOS("27.0")], targets: [
    .target(name: "CProcessInfo", linkerSettings: [.linkedLibrary("bsm")]),
    .executableTarget(name: "Profile", dependencies: ["CProcessInfo"])
])
''')

    def insert(file, line, code):
        path = target / (file + '.swift')
        text = path.read_text()
        assert text.count(line) == 1, line
        path.write_text(text.replace(line, line + '\n' + code))

    insert('GenerationStore', 'remaining -= chunk.count', '            Profile.bytes += chunk.count')
    insert('BottleStore', 'let opt = try directory("opt", at: root); defer { close(opt) }',
           '        Profile.scans += 1')
    insert('BottleStore', 'let prepared = plan', '        Profile.begin("seal")')
    insert('BottleStore', 'let result: String = try locked {', '            Profile.begin("activate")')
    insert('BottleStore', 'fsync(root) == 0 else { throw Self.failure() }\n            try recoverBottles()',
           '            Profile.journal = data')
    subprocess.run(['swift', 'build', '-c', 'release', '--product', 'Profile'], cwd=root, check=True)
    out = subprocess.check_output(['swift', 'build', '-c', 'release', '--show-bin-path'], cwd=root, text=True)
    shutil.copy(Path(out.strip()) / 'Profile', sys.argv[1])
