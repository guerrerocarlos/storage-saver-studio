"""Stage a release in the runner’s checkout of the shared tap before bottling."""
import hashlib
from pathlib import Path
import re
import sys

version = Path("VERSION").read_text().strip()
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    raise SystemExit("Invalid VERSION")
assets = Path(sys.argv[1])
tap = Path(sys.argv[2])
release = f"https://github.com/guerrerocarlos/storage-saver-studio/releases/download/v{version}"
archive = f"StorageSaverStudio-{version}-macos-arm64.tar.gz"


def digest(name):
    return hashlib.sha256((assets / name).read_bytes()).hexdigest()


def replace(text, pattern, replacement):
    result, count = re.subn(pattern, replacement, text, flags=re.MULTILINE)
    if count != 1:
        raise SystemExit(f"Expected one match for {pattern}, got {count}")
    return result


checks = (assets / "SHA256SUMS.txt").read_text()
# The first archive was added to v1.2.0 after its DMG and .deb were released.
if version == "1.2.0":
    checks = (assets / (archive + ".sha256")).read_text()
checksum = digest(archive)
if f"{checksum}  {archive}" not in checks.splitlines():
    raise SystemExit("Release archive checksum mismatch")

formula = tap / "Formula/storage-saver-studio.rb"
cask = tap / "Casks/storage-saver-studio-app.rb"
text = formula.read_text()
text = re.sub(r"^  bottle do\n.*?^  end\n\n", "", text, flags=re.M | re.S)
text = replace(text, r'^  url ".*"$', f'  url "{release}/{archive}"')
text = replace(text, r'^  version ".*"$', f'  version "{version}"')
text = replace(text, r'^  sha256 ".*"$', f'  sha256 "{checksum}"')
shortcut = replace(cask.read_text(), r'^  version ".*"$', f'  version "{version}"')
shortcut = replace(shortcut, r'^  sha256 ".*"$', f'  sha256 "{digest("SHA256SUMS.txt")}"')
formula.write_text(text)
cask.write_text(shortcut)
