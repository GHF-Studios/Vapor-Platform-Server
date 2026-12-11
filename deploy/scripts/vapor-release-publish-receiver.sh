#!/usr/bin/env bash
set -euo pipefail

# Forced-command receiver for the CI release key. One stream carries both
# signed candidates; the stable channel is activated only after both are ready.
if [[ "$(id -u)" -ne 0 ]]; then
  echo "error: release receiver must run as root through its dedicated sudo rule" >&2
  exit 1
fi
if [[ "${SSH_ORIGINAL_COMMAND:-}" != "publish stable-pair" ]]; then
  echo "error: allowed command is publish stable-pair" >&2
  exit 2
fi

checkout="${VAPOR_PLATFORM_CHECKOUT:-/opt/vapor-platform-server}"
pair_publisher="$checkout/deploy/scripts/publish-vapor-release-pair.sh"
public_key="${VAPOR_RELEASE_PUBLIC_KEY:-/etc/vapor-server/release-keys/vapor-release-2026-11-24.pem}"
updates_root="${VAPOR_UPDATES_ROOT:-/srv/vapor-storage/artifact}"
export VAPOR_UPDATES_ROOT="$updates_root"
if [[ ! -f "$pair_publisher" || -L "$pair_publisher" || ! -f "$public_key" || -L "$public_key" ]]; then
  echo "error: deployed paired publisher or trusted release public key is unavailable" >&2
  exit 1
fi

incoming_root="${VAPOR_RELEASE_INCOMING_ROOT:-/var/tmp}"
stage="$(mktemp -d "$incoming_root/vapor-release-incoming.XXXXXX")"
chmod 0700 "$stage"
cleanup() { rm -rf -- "$stage"; }
trap cleanup EXIT

validator="$stage/validate-pair.py"
cat > "$validator" <<'PY'
import os
import re
import sys
import tarfile
from pathlib import Path, PurePosixPath

root = Path(sys.argv[1])
platforms = ("linux-x86_64", "windows-x86_64")
setups = {"linux-x86_64": "vapor-setup", "windows-x86_64": "vapor-setup.exe"}
version_pattern = re.compile(r"^(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$")
files = {p: set() for p in platforms}
directories = {p: set() for p in platforms}
versions = {}
total = 0
entries = 0

try:
    archive = tarfile.open(fileobj=sys.stdin.buffer, mode="r|gz")
except tarfile.TarError as error:
    sys.exit(f"error: incoming stream is not a valid gzip tar bundle: {error}")

with archive:
    for member in archive:
        entries += 1
        if entries > 64:
            sys.exit("error: paired release bundle contains too many entries")
        name = member.name
        while name.startswith("./"):
            name = name[2:]
        if name in ("", ".") and member.isdir():
            continue
        if not name or "\\" in name:
            sys.exit("error: bundle contains an invalid path")
        path = PurePosixPath(name)
        if path.is_absolute() or any(part in ("", ".", "..") for part in path.parts):
            sys.exit(f"error: bundle contains an unsafe path: {member.name!r}")
        if not (member.isdir() or member.isfile()) or member.issym() or member.islnk():
            sys.exit(f"error: bundle contains a link or special file: {member.name!r}")
        if path.parts[0] not in platforms:
            sys.exit(f"error: bundle contains an unexpected top-level path: {member.name!r}")
        platform = path.parts[0]
        if len(path.parts) == 1:
            if not member.isdir():
                sys.exit("error: platform root must be a directory")
            continue
        relative = PurePosixPath(*path.parts[1:])
        normalized = "/".join(relative.parts)
        if member.isdir():
            if normalized in directories[platform]:
                sys.exit(f"error: bundle repeats directory: {platform}/{normalized}")
            directories[platform].add(normalized)
            if normalized not in {"channels", "channels/stable", "releases"} and not re.fullmatch(r"releases/[^/]+(?:/[^/]+)?", normalized):
                sys.exit(f"error: unexpected bundle directory: {platform}/{normalized}")
            continue
        if normalized in files[platform]:
            sys.exit(f"error: bundle repeats file: {platform}/{normalized}")
        if normalized == f"channels/stable/{platform}.version":
            destination = root / platform / normalized
        elif normalized.startswith("releases/"):
            parts = relative.parts
            if len(parts) != 4 or parts[2] != platform or not version_pattern.fullmatch(parts[1]):
                sys.exit(f"error: release path does not match {platform}: {normalized}")
            if platform in versions and versions[platform] != parts[1]:
                sys.exit(f"error: {platform} bundle contains multiple versions")
            versions[platform] = parts[1]
            if parts[3] not in {"manifest.json", "manifest.json.sig", "vapor.tar.gz", setups[platform], "openssh.tar.gz", "openssh-source.tar.gz", "openssh-notices.tar.gz"}:
                sys.exit(f"error: unexpected release file: {normalized}")
            destination = root / platform / normalized
        else:
            sys.exit(f"error: unexpected bundle file: {platform}/{normalized}")

        maximum = 8 * 1024**3
        if normalized.endswith("manifest.json"):
            maximum = 64 * 1024
        elif normalized.endswith("manifest.json.sig"):
            maximum = 128
        elif normalized.endswith(".version"):
            maximum = 256
        elif normalized.endswith(("vapor-setup", "vapor-setup.exe")):
            maximum = 512 * 1024**2
        elif normalized.endswith("/openssh.tar.gz"):
            maximum = 512 * 1024**2
        elif normalized.endswith("/openssh-source.tar.gz"):
            maximum = 128 * 1024**2
        elif normalized.endswith("/openssh-notices.tar.gz"):
            maximum = 8 * 1024**2
        if member.size < 0 or member.size > maximum:
            sys.exit(f"error: file size is outside policy: {platform}/{normalized}")
        total += member.size
        if total > 16 * 1024**3:
            sys.exit("error: paired release bundle exceeds the size limit")
        destination.parent.mkdir(parents=True, exist_ok=True)
        source = archive.extractfile(member)
        if source is None:
            sys.exit(f"error: could not read bundle file: {normalized}")
        remaining = member.size
        with source, destination.open("xb") as output:
            while remaining:
                block = source.read(min(1024 * 1024, remaining))
                if not block:
                    sys.exit(f"error: truncated bundle file: {normalized}")
                output.write(block)
                remaining -= len(block)
        os.chmod(destination, 0o600)
        files[platform].add(normalized)

for platform in platforms:
    version = versions.get(platform)
    if version is None:
        sys.exit(f"error: {platform} bundle has no release archive")
    release_prefix = f"releases/{version}/{platform}/"
    openssh_assets = {release_prefix + "openssh.tar.gz", release_prefix + "openssh-source.tar.gz", release_prefix + "openssh-notices.tar.gz"}
    present = files[platform] & openssh_assets
    if present and present != openssh_assets:
        sys.exit(f"error: {platform} managed OpenSSH asset trio is incomplete")
    expected_files = {
        f"channels/stable/{platform}.version",
        f"releases/{version}/{platform}/manifest.json",
        f"releases/{version}/{platform}/manifest.json.sig",
        f"releases/{version}/{platform}/vapor.tar.gz",
        f"releases/{version}/{platform}/{setups[platform]}",
    } | present
    if files[platform] != expected_files:
        sys.exit(f"error: {platform} file set is incomplete or unexpected: {sorted(files[platform] ^ expected_files)}")
    expected_dirs = {"channels", "channels/stable", "releases", f"releases/{version}", f"releases/{version}/{platform}"}
    if directories[platform] != expected_dirs:
        sys.exit(f"error: {platform} directory set is incomplete or unexpected: {sorted(directories[platform] ^ expected_dirs)}")
    pointer = (root / platform / f"channels/stable/{platform}.version").read_text().strip()
    if pointer != version:
        sys.exit(f"error: {platform} pointer does not match its release version")

if versions[platforms[0]] != versions[platforms[1]]:
    sys.exit("error: Linux and Windows signed candidates must have the same version")
PY

python3 "$validator" "$stage"
bash "$pair_publisher" "$stage" "$public_key" vapor-release-2026-11-24
