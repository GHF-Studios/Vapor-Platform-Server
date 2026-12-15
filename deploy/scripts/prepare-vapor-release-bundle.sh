#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage:
  prepare-vapor-release-bundle.sh ARCHIVE VERSION CHANNEL PLATFORM MINIMUM_UPDATER_VERSION KEY_ID ED25519_PRIVATE_KEY OUTPUT_DIRECTORY [RELEASE_NOTES_URL [OPENSSH_VERSION OPENSSH_ARCHIVE OPENSSH_SOURCE_BUNDLE OPENSSH_NOTICES_BUNDLE]]

Prepares a signed, immutable Vapor release bundle on the operator's machine.
The private key is read locally and is never copied into the bundle.
EOF
}

if [ "$#" -ne 8 ] && [ "$#" -ne 9 ] && [ "$#" -ne 13 ]; then
  usage
  exit 2
fi

archive_input="$1"
release_version="$2"
release_channel="$3"
release_platform="$4"
minimum_updater_version="$5"
release_key_id="$6"
signing_key_input="$7"
output_input="$8"
release_notes_url="${9:-https://vapor.ghf-studios.site/docs/}"
openssh_version="${10:-}"
openssh_archive_input="${11:-}"
openssh_source_input="${12:-}"
openssh_notices_input="${13:-}"
public_origin="${VAPOR_RELEASE_PUBLIC_ORIGIN:-https://vapor.ghf-studios.site}"

safe_path_segment='^[A-Za-z0-9][A-Za-z0-9._+-]{0,99}$'
for value_name in release_version release_channel release_key_id; do
  value="${!value_name}"
  if [[ ! "$value" =~ $safe_path_segment ]]; then
    echo "error: $value_name must be a safe ASCII path/identifier segment" >&2
    exit 2
  fi
done

if [[ "$release_platform" != "windows-x86_64" && "$release_platform" != "linux-x86_64" ]]; then
  echo "error: supported release platforms are windows-x86_64 and linux-x86_64" >&2
  exit 2
fi

for command_name in openssl python3 od tr; do
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "error: required command is unavailable: $command_name" >&2
    exit 1
  fi
done

if [ ! -f "$archive_input" ] || [ ! -f "$signing_key_input" ]; then
  echo "error: archive and signing key must both be regular files" >&2
  exit 1
fi
if [ -n "$openssh_version" ]; then
if [[ ! "$openssh_version" =~ $safe_path_segment ]]; then
    echo "error: OPENSSH_VERSION must be a safe upstream label" >&2
    exit 2
  fi
  for path in "$openssh_archive_input" "$openssh_source_input" "$openssh_notices_input"; do
    if [ ! -f "$path" ] || [ -L "$path" ]; then
      echo "error: all managed OpenSSH inputs must be regular files" >&2
      exit 1
    fi
  done
fi
if [ "$#" -eq 13 ] && [ -z "$openssh_version" ]; then
  echo "error: OPENSSH_VERSION is required when managed OpenSSH assets are supplied" >&2
  exit 2
fi

archive_path="$(cd -- "$(dirname -- "$archive_input")" && pwd)/$(basename -- "$archive_input")"
signing_key_path="$(cd -- "$(dirname -- "$signing_key_input")" && pwd)/$(basename -- "$signing_key_input")"
output_parent_input="$(dirname -- "$output_input")"
output_name="$(basename -- "$output_input")"
mkdir -p -- "$output_parent_input"
output_parent="$(cd -- "$output_parent_input" && pwd)"
output_directory="$output_parent/$output_name"
openssh_archive_path=""
openssh_source_path=""
openssh_notices_path=""
if [ -n "$openssh_version" ]; then
  openssh_archive_path="$(cd -- "$(dirname -- "$openssh_archive_input")" && pwd)/$(basename -- "$openssh_archive_input")"
  openssh_source_path="$(cd -- "$(dirname -- "$openssh_source_input")" && pwd)/$(basename -- "$openssh_source_input")"
  openssh_notices_path="$(cd -- "$(dirname -- "$openssh_notices_input")" && pwd)/$(basename -- "$openssh_notices_input")"
fi

if [ -e "$output_directory" ]; then
  echo "error: output already exists; immutable bundles are never overwritten: $output_directory" >&2
  exit 1
fi

bundle_temp="$(mktemp -d "$output_parent/.vapor-release.XXXXXX")"
cleanup() {
  if [ -n "${bundle_temp:-}" ] && [ -d "$bundle_temp" ]; then
    rm -rf -- "$bundle_temp"
  fi
}
trap cleanup EXIT

release_directory="$bundle_temp/releases/$release_version/$release_platform"
mkdir -p -- "$release_directory" "$bundle_temp/channels/$release_channel"
install -m 0644 -- "$archive_path" "$release_directory/vapor.tar.gz"
if [ -n "$openssh_version" ]; then
  install -m 0644 -- "$openssh_archive_path" "$release_directory/openssh.tar.gz"
  install -m 0644 -- "$openssh_source_path" "$release_directory/openssh-source.tar.gz"
  install -m 0644 -- "$openssh_notices_path" "$release_directory/openssh-notices.tar.gz"
fi
case "$release_platform" in
  windows-x86_64) setup_name=vapor-setup.exe ;;
  linux-x86_64) setup_name=vapor-setup ;;
esac

export VAPOR_RELEASE_ARCHIVE="$release_directory/vapor.tar.gz"
export VAPOR_RELEASE_SETUP="$release_directory/$setup_name"
export VAPOR_RELEASE_VERSION="$release_version"
export VAPOR_RELEASE_CHANNEL="$release_channel"
export VAPOR_RELEASE_PLATFORM="$release_platform"
export VAPOR_RELEASE_MINIMUM_UPDATER="$minimum_updater_version"
export VAPOR_RELEASE_KEY_ID="$release_key_id"
export VAPOR_RELEASE_NOTES_URL="$release_notes_url"
export VAPOR_RELEASE_PUBLIC_ORIGIN="$public_origin"
export VAPOR_RELEASE_MANIFEST="$release_directory/manifest.json"
export VAPOR_RELEASE_OPENSSH_VERSION="$openssh_version"
export VAPOR_RELEASE_OPENSSH_ARTIFACT="$release_directory/openssh.tar.gz"
export VAPOR_RELEASE_OPENSSH_SOURCE="$release_directory/openssh-source.tar.gz"
export VAPOR_RELEASE_OPENSSH_NOTICES="$release_directory/openssh-notices.tar.gz"

python3 - <<'PY'
import hashlib
import json
import os
import re
import sys
import tarfile
import tomllib
from pathlib import PurePosixPath
from urllib.parse import urlparse

numeric = r"(?:0|[1-9][0-9]*)"
pre_id = r"(?:0|[1-9][0-9]*|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*)"
build_id = r"[0-9A-Za-z-]+"
semver = re.compile(rf"^{numeric}\.{numeric}\.{numeric}(?:-{pre_id}(?:\.{pre_id})*)?(?:\+{build_id}(?:\.{build_id})*)?$")
segment = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]{0,99}$")

version = os.environ["VAPOR_RELEASE_VERSION"]
minimum = os.environ["VAPOR_RELEASE_MINIMUM_UPDATER"]
openssh_version = os.environ["VAPOR_RELEASE_OPENSSH_VERSION"]
channel = os.environ["VAPOR_RELEASE_CHANNEL"]
key_id = os.environ["VAPOR_RELEASE_KEY_ID"]
platform = os.environ["VAPOR_RELEASE_PLATFORM"]
origin = os.environ["VAPOR_RELEASE_PUBLIC_ORIGIN"].rstrip("/")
notes_url = os.environ["VAPOR_RELEASE_NOTES_URL"]
archive_path = os.environ["VAPOR_RELEASE_ARCHIVE"]

if not semver.fullmatch(version) or not semver.fullmatch(minimum):
    sys.exit("error: release and minimum-updater versions must be valid SemVer")
if openssh_version and not segment.fullmatch(openssh_version):
    sys.exit("error: managed OpenSSH version label is invalid")
if platform not in {"windows-x86_64", "linux-x86_64"}:
    sys.exit("error: unsupported release platform")
if not segment.fullmatch(channel) or not segment.fullmatch(key_id):
    sys.exit("error: channel and key id must be safe ASCII path/identifier values")
parsed_origin = urlparse(origin)
if (
    origin != "https://vapor.ghf-studios.site"
    or
    parsed_origin.scheme != "https"
    or not parsed_origin.netloc
    or parsed_origin.path
    or parsed_origin.query
    or parsed_origin.fragment
    or parsed_origin.username
    or parsed_origin.password
):
    sys.exit("error: public origin must be an HTTPS origin without a path")
if notes_url:
    try:
        parsed_notes = urlparse(notes_url)
        notes_port = parsed_notes.port
    except ValueError:
        sys.exit("error: release notes URL is invalid")
    if (
        parsed_notes.scheme != "https"
        or parsed_notes.hostname != "vapor.ghf-studios.site"
        or parsed_notes.username
        or parsed_notes.password
        or notes_port is not None
        or parsed_notes.query
        or parsed_notes.fragment
    ):
        sys.exit("error: release notes URL must use the Vapor HTTPS origin without query/fragment")

digest = hashlib.sha256()
size = 0
with open(archive_path, "rb") as archive:
    for block in iter(lambda: archive.read(1024 * 1024), b""):
        size += len(block)
        digest.update(block)
if size == 0:
    sys.exit("error: release archive is empty")

member_count = 0
unpacked_size = 0
archive_paths = set()
product_manifest = None
standalone_release_manifest = None
setup_member = None
setup_digest = hashlib.sha256()
setup_size = 0
target = {
    "windows-x86_64": "x86_64-pc-windows-gnullvm",
    "linux-x86_64": "x86_64-unknown-linux-gnu",
}[platform]
required_runtime = {
    "windows-x86_64": [
        f"bin/{target}/vapor-entrypoint.exe",
        f"bin/{target}/vapor.exe",
        f"bin/{target}/vapor-installer.exe",
        f"bin/{target}/vapor-setup.exe",
        f"bin/{target}/vapor-gui.exe",
        f"bin/{target}/vapor-client-service.exe",
        f"bin/{target}/vapor-ide-host.exe",
        f"bin/{target}/steam_api64.dll",
        f"bin/{target}/libunwind.dll",
    ],
    "linux-x86_64": [
        f"bin/{target}/vapor-entrypoint",
        f"bin/{target}/vapor",
        f"bin/{target}/vapor-installer",
        f"bin/{target}/vapor-setup",
        f"bin/{target}/vapor-gui",
        f"bin/{target}/vapor-client-service",
        f"bin/{target}/vapor-ide-host",
        f"bin/{target}/libsteam_api.so",
    ],
}[platform]
try:
    with tarfile.open(archive_path, mode="r:gz") as package:
        for member in package:
            member_count += 1
            if member_count > 100_000:
                sys.exit("error: release archive contains too many entries")
            name = member.name
            path = PurePosixPath(name)
            if (
                not name
                or "\\" in name
                or path.is_absolute()
                or re.match(r"^[A-Za-z]:", name)
                or ".." in path.parts
                or any(part.endswith((".", " ")) or ":" in part for part in path.parts)
            ):
                sys.exit(f"error: unsafe Windows archive path: {name!r}")
            if not (member.isfile() or member.isdir()):
                sys.exit(f"error: unsupported archive entry type: {name!r}")
            folded_parts = {part.casefold() for part in path.parts}
            if folded_parts.intersection({"madmax", "mad max", "madmaxmodding", "steamapps"}) or path.name.casefold() in {
                "madmax.exe",
                "madmax_dx11.exe",
                "madmaxmodding.asi",
            }:
                sys.exit(f"error: release archive appears to contain Mad Max game files: {name!r}")
            normalized = "/".join(part.casefold() for part in path.parts if part not in ("", "."))
            if normalized in {"content/default", "content/installed", "content/packages"} or normalized.startswith(("content/default/", "content/installed/", "content/packages/")):
                sys.exit(f"error: release archive contains Steam/game payload: {name!r}")
            if normalized:
                if normalized in archive_paths:
                    sys.exit(f"error: release archive contains duplicate or case-colliding paths: {name!r}")
                archive_paths.add(normalized)
            if normalized in {"product.vapor.toml", "standalone-release.vapor.toml"}:
                if not member.isfile() or member.size == 0 or member.size > 64 * 1024:
                    sys.exit(f"error: {path.name} must be a non-empty regular file no larger than 64 KiB")
                stream = package.extractfile(member)
                if stream is None:
                    sys.exit(f"error: could not read {path.name} from the release archive")
                try:
                    manifest_text = stream.read(64 * 1024 + 1).decode("utf-8")
                except UnicodeDecodeError:
                    sys.exit(f"error: {path.name} must contain UTF-8 TOML")
                if normalized == "product.vapor.toml":
                    product_manifest = manifest_text
                else:
                    standalone_release_manifest = manifest_text
            if normalized == "app.vapor.toml":
                sys.exit("error: release archive must not contain App.vapor.toml; app/depot identity is separate from the Vapor product")
            setup_relative = f"bin/{target}/{os.path.basename(os.environ['VAPOR_RELEASE_SETUP'])}".casefold()
            if normalized == setup_relative:
                if not member.isfile() or member.size == 0 or member.size > 512 * 1024 * 1024:
                    sys.exit("error: standalone setup binary is not a regular bounded file")
                setup_stream = package.extractfile(member)
                if setup_stream is None:
                    sys.exit("error: could not read the standalone setup executable from the archive")
                with open(os.environ["VAPOR_RELEASE_SETUP"], "wb") as setup_output:
                    for block in iter(lambda: setup_stream.read(1024 * 1024), b""):
                        setup_size += len(block)
                        setup_digest.update(block)
                        setup_output.write(block)
                if setup_size != member.size:
                    sys.exit("error: extracted standalone setup size does not match its archive entry")
                setup_member = member
            unpacked_size += member.size
            if unpacked_size > 8 * 1024 * 1024 * 1024:
                sys.exit("error: release archive expands beyond the 8 GiB package limit")
except (OSError, tarfile.TarError) as error:
    sys.exit(f"error: release must be a readable gzip tar archive: {error}")
if member_count == 0:
    sys.exit("error: release archive contains no files")
if product_manifest is None:
    sys.exit("error: archive must contain Product.vapor.toml")
if standalone_release_manifest is None:
    sys.exit("error: archive must contain Standalone-Release.vapor.toml")
try:
    product_data = tomllib.loads(product_manifest)
    release_data = tomllib.loads(standalone_release_manifest)
except tomllib.TOMLDecodeError as error:
    sys.exit(f"error: standalone product and release manifests must be valid TOML: {error}")
product = product_data.get("product")
if (
    type(product_data.get("schema")) is not int
    or product_data["schema"] != 1
    or not isinstance(product, dict)
    or product.get("name") != "vapor"
    or product.get("organization") != "ghf-studios"
):
    sys.exit("error: Product.vapor.toml does not identify the Vapor product")
release = release_data.get("release")
payload = release_data.get("payload")
if (
    type(release_data.get("schema")) is not int
    or release_data["schema"] != 1
    or not isinstance(release, dict)
    or release.get("product") != "ghf-studios/vapor"
    or not isinstance(payload, dict)
    or not isinstance(payload.get("targets"), list)
    or target not in payload["targets"]
):
    sys.exit("error: Standalone-Release.vapor.toml does not declare this Vapor product and target")
missing_runtime = sorted(set(required_runtime) - archive_paths)
if missing_runtime:
    sys.exit("error: release archive is missing required runtime files: " + ", ".join(missing_runtime))
if setup_member is None:
    sys.exit("error: release archive is missing the standalone setup executable")
if setup_size == 0:
    sys.exit("error: extracted standalone setup executable is empty")

manifest = {
    "schema": 3 if openssh_version else 1,
    "key_id": key_id,
    "version": version,
    "channel": channel,
    "platform": platform,
    "minimum_updater_version": minimum,
    "artifact": {
        "url": f"{origin}/api/updates/v1/vapor/releases/{version}/{platform}/vapor.tar.gz",
        "size": size,
        "sha256": digest.hexdigest(),
    },
    "setup": {
        "url": f"{origin}/api/updates/v1/vapor/releases/{version}/{platform}/{os.path.basename(os.environ['VAPOR_RELEASE_SETUP'])}",
        "size": setup_size,
        "sha256": setup_digest.hexdigest(),
    },
    "release_notes_url": notes_url,
}
if openssh_version:
    def digest_openssh_file(path, maximum_size):
        digest = hashlib.sha256()
        size = 0
        with open(path, "rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                size += len(block)
                if size > maximum_size:
                    sys.exit(f"error: managed OpenSSH asset exceeds its size limit: {path}")
                digest.update(block)
        if size == 0:
            sys.exit(f"error: managed OpenSSH asset is empty: {path}")
        return {"size": size, "sha256": digest.hexdigest()}

    base = f"{origin}/api/updates/v1/vapor/releases/{version}/{platform}"
    managed_openssh = {"version": openssh_version, "platform": platform}
    for field, env_name, file_name, maximum_size in (
        ("artifact", "VAPOR_RELEASE_OPENSSH_ARTIFACT", "openssh.tar.gz", 512 * 1024**2),
        ("source", "VAPOR_RELEASE_OPENSSH_SOURCE", "openssh-source.tar.gz", 128 * 1024**2),
        ("notices", "VAPOR_RELEASE_OPENSSH_NOTICES", "openssh-notices.tar.gz", 8 * 1024**2),
    ):
        record = digest_openssh_file(os.environ[env_name], maximum_size)
        record["url"] = f"{base}/{file_name}"
        managed_openssh[field] = record
    manifest["managed_openssh"] = managed_openssh
encoded = (json.dumps(manifest, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n").encode()
with open(os.environ["VAPOR_RELEASE_MANIFEST"], "wb") as output:
    output.write(encoded)
PY

openssl pkeyutl -sign -rawin \
  -inkey "$signing_key_path" \
  -in "$release_directory/manifest.json" \
  -out "$bundle_temp/signature.raw"
openssl pkey -in "$signing_key_path" -pubout -out "$bundle_temp/signing-public.pem" >/dev/null
openssl pkeyutl -verify -pubin -inkey "$bundle_temp/signing-public.pem" -rawin \
  -in "$release_directory/manifest.json" \
  -sigfile "$bundle_temp/signature.raw" >/dev/null
od -An -vtx1 "$bundle_temp/signature.raw" | tr -d ' \n' > "$release_directory/manifest.json.sig"
rm -f -- "$bundle_temp/signature.raw" "$bundle_temp/signing-public.pem"
printf '%s\n' "$release_version" > "$bundle_temp/channels/$release_channel/$release_platform.version"
chmod 0644 "$release_directory/manifest.json" "$release_directory/manifest.json.sig" \
  "$bundle_temp/channels/$release_channel/$release_platform.version"

mv -T -- "$bundle_temp" "$output_directory"
bundle_temp=""
echo "Prepared signed Vapor release bundle: $output_directory"
