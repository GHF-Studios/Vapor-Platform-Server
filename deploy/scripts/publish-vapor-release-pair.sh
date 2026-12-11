#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "Usage: publish-vapor-release-pair.sh BUNDLE_ROOT ED25519_PUBLIC_KEY EXPECTED_KEY_ID" >&2
  exit 2
fi

bundle_root="$(cd -- "$1" && pwd -P)"
public_key="$2"
expected_key_id="$3"
updates_root_input="${VAPOR_UPDATES_ROOT:?VAPOR_UPDATES_ROOT must be set}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
publisher="$SCRIPT_DIR/publish-vapor-release-bundle.sh"
source "$SCRIPT_DIR/lib.sh"
require_vapor_storage_root "$updates_root_input" artifact

if ! command -v flock >/dev/null 2>&1; then
  echo "error: flock is required to serialize Artifact publication" >&2
  exit 1
fi
artifact_lock="${VAPOR_ARTIFACT_STORAGE_LOCK:-/run/vapor-artifact-storage.lock}"
exec 8>"$artifact_lock"
if ! flock -n 8; then
  echo "error: Artifact storage is being exported, restored, or migrated; retry publication" >&2
  exit 1
fi

linux_bundle="$bundle_root/linux-x86_64"
windows_bundle="$bundle_root/windows-x86_64"
for path in "$linux_bundle" "$windows_bundle"; do
  if [ ! -d "$path" ] || [ -L "$path" ]; then
    echo "error: paired release bundle is missing a platform directory: $path" >&2
    exit 1
  fi
done
if find "$bundle_root" -type l -print -quit | grep -q .; then
  echo "error: paired release bundle must not contain symbolic links" >&2
  exit 1
fi

linux_version_path="$linux_bundle/channels/stable/linux-x86_64.version"
windows_version_path="$windows_bundle/channels/stable/windows-x86_64.version"
if [ ! -f "$linux_version_path" ] || [ ! -f "$windows_version_path" ]; then
  echo "error: paired bundles must each declare a stable version pointer" >&2
  exit 1
fi
linux_version="$(tr -d '\r\n' < "$linux_version_path")"
windows_version="$(tr -d '\r\n' < "$windows_version_path")"
if [ -z "$linux_version" ] || [ "$linux_version" != "$windows_version" ]; then
  echo "error: Linux and Windows candidate versions must match" >&2
  exit 1
fi

export VAPOR_UPDATES_ROOT="$updates_root_input"
export VAPOR_ARTIFACT_STORAGE_LOCK_HELD=1
export VAPOR_RELEASE_SKIP_CHANNEL_POINTER=1
export VAPOR_RELEASE_ALLOW_IDENTICAL_EXISTING=1
bash "$publisher" "$linux_bundle" "$public_key" "$expected_key_id"
bash "$publisher" "$windows_bundle" "$public_key" "$expected_key_id"

channel_directory="$updates_root_input/channels/stable"
mkdir -p -- "$channel_directory"
active_temp="$(mktemp "$channel_directory/.active.version.XXXXXX")"
trap 'rm -f -- "$active_temp"' EXIT
printf '%s\n' "$linux_version" > "$active_temp"
chmod 0644 "$active_temp"
mv -f -- "$active_temp" "$channel_directory/active.version"
active_temp=""

# Keep the legacy per-platform pointers useful for older service instances and
# admin inventory. New Artifact API instances resolve both latest routes from
# the single active.version file above.
for platform in linux-x86_64 windows-x86_64; do
  pointer_temp=""
  if pointer_temp="$(mktemp "$channel_directory/.${platform}.version.XXXXXX" 2>/dev/null)" \
    && printf '%s\n' "$linux_version" > "$pointer_temp" \
    && chmod 0644 "$pointer_temp" \
    && mv -f -- "$pointer_temp" "$channel_directory/$platform.version"; then
    :
  else
    rm -f -- "$pointer_temp"
    echo "warning: shared stable pointer is active, but could not refresh legacy $platform.version mirror" >&2
  fi
done

echo "Published Vapor $linux_version (stable Linux/Windows pair) to $updates_root_input"
