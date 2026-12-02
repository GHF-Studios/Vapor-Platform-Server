#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"
require_root

RESTORE_MODE=0
PREFLIGHT_ONLY=0
if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != "--restore" ] && [ "$1" != "--preflight" ]; }; then
  echo "usage: configure-storage-box.sh [--restore|--preflight]" >&2
  exit 2
fi
if [ "$#" -eq 1 ] && [ "$1" = "--restore" ]; then RESTORE_MODE=1; fi
if [ "$#" -eq 1 ] && [ "$1" = "--preflight" ]; then PREFLIGHT_ONLY=1; fi

STORAGE_HOST="${VAPOR_STORAGE_BOX_HOST:-u736941.your-storagebox.de}"
STORAGE_SHARE="${VAPOR_STORAGE_BOX_SHARE:-backup}"
STORAGE_USER="${VAPOR_STORAGE_BOX_USER:-u736941}"
STORAGE_MOUNT="${VAPOR_STORAGE_MOUNT:-/srv/vapor-storage}"
STORAGE_CREDENTIALS="${VAPOR_STORAGE_CREDENTIALS:-${VAPOR_CONFIG_DIR}/storage-box.credentials}"
ARTIFACT_ROOT="${VAPOR_UPDATES_ROOT:-${STORAGE_MOUNT}/artifact}"
BUILD_CACHE_ROOT="${VAPOR_BUILD_CACHE_ROOT:-${STORAGE_MOUNT}/build-cache}"
MOUNT_UNIT="srv-vapor\\x2dstorage.mount"
UNIT_SOURCE="${DEPLOY_DIR}/systemd/srv-vapor\\x2dstorage.mount.in"
UNIT_DESTINATION="/etc/systemd/system/${MOUNT_UNIT}"
TREE_MANIFEST="${SCRIPT_DIR}/storage-tree-manifest.py"
MIGRATION_STATE="${VAPOR_CONFIG_DIR}/storage-box.state"

fail() { echo "storage-box: error: $*" >&2; exit 1; }
MIGRATION_SERVICE_STARTED=0
MIGRATION_SERVICES_WERE_ACTIVE=()
unit_tmp=""
restore_migration_services_on_error() {
  local status=$?
  trap - EXIT
  if [ -n "${unit_tmp}" ]; then
    rm -f -- "${unit_tmp}" || true
  fi
  if [ "${status}" -ne 0 ] && [ "${MIGRATION_SERVICE_STARTED}" = 1 ]; then
    for service in "${MIGRATION_SERVICES_WERE_ACTIVE[@]}"; do
      systemctl start "${service}" || echo "storage-box: warning: could not restart ${service} after migration failure" >&2
    done
  fi
  exit "${status}"
}
trap restore_migration_services_on_error EXIT

[[ "${STORAGE_HOST}" =~ ^[A-Za-z0-9.-]+$ ]] || fail "invalid Storage Box host"
[[ "${STORAGE_SHARE}" =~ ^[A-Za-z0-9_-]+$ ]] || fail "invalid Storage Box share"
[[ "${STORAGE_MOUNT}" == /* && "${ARTIFACT_ROOT}" == "${STORAGE_MOUNT}/"* && "${BUILD_CACHE_ROOT}" == "${STORAGE_MOUNT}/"* ]] \
  || fail "storage mount and service roots must be absolute and roots must be beneath the mount"
[[ "${STORAGE_CREDENTIALS}" =~ ^[A-Za-z0-9_./-]+$ ]] \
  || fail "credentials path must use only safe absolute path characters"
[[ "${STORAGE_CREDENTIALS}" == /* ]] || fail "credentials path must be absolute"
[[ "${STORAGE_USER}" =~ ^[A-Za-z0-9_.-]+$ ]] || fail "invalid Storage Box username"
[[ "${STORAGE_MOUNT}" == /srv/vapor-storage ]] || fail "this mount unit supports only /srv/vapor-storage"
[[ "${ARTIFACT_ROOT}" == /srv/vapor-storage/artifact ]] || fail "Artifact root must be /srv/vapor-storage/artifact"
[[ "${BUILD_CACHE_ROOT}" == /srv/vapor-storage/build-cache ]] || fail "Build Cache root must be /srv/vapor-storage/build-cache"

if [ ! -f "${STORAGE_CREDENTIALS}" ] || [ -L "${STORAGE_CREDENTIALS}" ]; then
  fail "missing regular credentials file at ${STORAGE_CREDENTIALS}; create it on the host without exposing its contents"
fi
if [ "$(stat -c '%u:%a' -- "${STORAGE_CREDENTIALS}")" != "0:600" ]; then
  fail "credentials file must be owned by root and have mode 0600"
fi
if ! awk -v user="${STORAGE_USER}" '
  BEGIN { username = 0; password = 0 }
  $0 == "username=" user { username = 1 }
  /^password=.+$/ { password = 1 }
  END { exit !(username && password) }
' "${STORAGE_CREDENTIALS}"; then
  fail "credentials file must contain the configured username and a non-empty password"
fi
command -v mount.cifs >/dev/null 2>&1 || fail "cifs-utils is required (mount.cifs was not found)"
command -v findmnt >/dev/null 2>&1 || fail "findmnt is required"
command -v runuser >/dev/null 2>&1 || fail "runuser is required"
command -v timeout >/dev/null 2>&1 || fail "timeout is required for bounded Storage Box probes"
id -u "${VAPOR_USER}" >/dev/null 2>&1 || fail "service user ${VAPOR_USER} does not exist"
id -g "${VAPOR_GROUP}" >/dev/null 2>&1 || fail "service group ${VAPOR_GROUP} does not exist"
[ -f "${UNIT_SOURCE}" ] || fail "mount unit template is missing"
[ -f "${TREE_MANIFEST}" ] || fail "tree-manifest verifier is missing"

install -d -o root -g root -m 0755 "${STORAGE_MOUNT}" /etc/systemd/system
if [ -L "${UNIT_DESTINATION}" ]; then
  fail "refusing to replace a symlinked mount unit"
fi
if ! mountpoint -q "${STORAGE_MOUNT}" && \
  [ -n "$(find "${STORAGE_MOUNT}" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
  fail "unmounted mountpoint contains local files; preserve and inspect them before mounting"
fi
unit_tmp="$(mktemp /etc/systemd/system/.srv-vapor-storage.mount.XXXXXX)"
sed \
  -e "s|@STORAGE_HOST@|${STORAGE_HOST}|g" \
  -e "s|@STORAGE_SHARE@|${STORAGE_SHARE}|g" \
  -e "s|@CREDENTIALS@|${STORAGE_CREDENTIALS}|g" \
  -e "s|@VAPOR_UID@|$(id -u "${VAPOR_USER}")|g" \
  -e "s|@VAPOR_GID@|$(id -g "${VAPOR_GROUP}")|g" \
  "${UNIT_SOURCE}" > "${unit_tmp}"
chown root:root "${unit_tmp}"
chmod 0644 "${unit_tmp}"
mv -f -- "${unit_tmp}" "${UNIT_DESTINATION}"
unit_tmp=""
systemctl daemon-reload
systemctl enable "${MOUNT_UNIT}"

expected_source="//${STORAGE_HOST}/${STORAGE_SHARE}"
if mountpoint -q "${STORAGE_MOUNT}"; then
  actual="$(findmnt -rn -M "${STORAGE_MOUNT}" -o FSTYPE,SOURCE || true)"
  if [ "${actual}" != "cifs ${expected_source}" ]; then
    fail "${STORAGE_MOUNT} is already mounted from an unexpected filesystem or source"
  fi
else
  systemctl start "${MOUNT_UNIT}"
fi
mountpoint -q "${STORAGE_MOUNT}" || fail "Storage Box did not mount at ${STORAGE_MOUNT}"
actual="$(findmnt -rn -M "${STORAGE_MOUNT}" -o FSTYPE,SOURCE || true)"
[ "${actual}" = "cifs ${expected_source}" ] || fail "mounted source/type does not match the configured Storage Box"

runuser -u "${VAPOR_USER}" -- test -w "${STORAGE_MOUNT}" || fail "Storage Box mount is not writable by ${VAPOR_USER}"
probe_source="$(timeout 30s runuser -u "${VAPOR_USER}" -- mktemp "${STORAGE_MOUNT}/.vapor-probe.XXXXXXXX")" \
  || fail "Storage Box could not create a probe file"
probe_renamed="${probe_source}.renamed"
probe_token="$(openssl rand -hex 16)"
if ! timeout 30s runuser -u "${VAPOR_USER}" -- sh -c \
  'printf "%s" "$1" > "$2" && mv -- "$2" "$3" && [ "$(cat -- "$3")" = "$1" ] && rm -f -- "$3"' \
  sh "${probe_token}" "${probe_source}" "${probe_renamed}"; then
  timeout 5s runuser -u "${VAPOR_USER}" -- rm -f -- "${probe_source}" "${probe_renamed}" >/dev/null 2>&1 || true
  fail "Storage Box write/read/rename probe failed or exceeded 30 seconds"
fi
if [ "${PREFLIGHT_ONLY}" = 1 ]; then
  echo "storage-box: mount, credentials, and bounded write/read/rename probe verified; migration was not run"
  exit 0
fi

migration_lock=/run/vapor-storage-migration.lock
command -v flock >/dev/null 2>&1 || fail "flock is required for storage migration locking"
exec 8>"${migration_lock}"
flock -n 8 || fail "another storage migration is active"
exec 7>/run/vapor-artifact-storage.lock
flock -n 7 || fail "Artifact publication, export, or restore is active; retry storage migration"

migrate_tree() {
  local name="$1" source="$2" destination="$3" stage source_manifest destination_manifest
  if [ "${RESTORE_MODE}" = 1 ] && [ "${name}" = build-cache ] \
    && [ ! -e "${destination}" ] && [ ! -L "${destination}" ]; then
    mkdir -p -- "${destination}"
    echo "storage-box: restore mode initialized an empty rebuildable Build Cache root"
    return
  fi
  if [ ! -e "${source}" ] && [ "${RESTORE_MODE}" = 1 ]; then
    if [ ! -e "${destination}" ]; then mkdir -p -- "${destination}"; fi
    echo "storage-box: restore mode retained or initialized ${name} root"
    return
  fi
  if [ ! -d "${source}" ] || [ -L "${source}" ]; then
    fail "legacy source is not a regular directory: ${source}"
  fi
  source_manifest="$(mktemp /var/tmp/vapor-storage-source.XXXXXX)"
  destination_manifest="$(mktemp /var/tmp/vapor-storage-destination.XXXXXX)"
  if ! python3 "${TREE_MANIFEST}" "${source}" > "${source_manifest}"; then
    rm -f -- "${source_manifest}" "${destination_manifest}"
    fail "legacy ${name} tree contains unsupported data"
  fi
  if [ -e "${destination}" ] || [ -L "${destination}" ]; then
    [ -d "${destination}" ] && [ ! -L "${destination}" ] \
      || { rm -f -- "${source_manifest}" "${destination_manifest}"; fail "remote ${name} root is not a directory"; }
    if ! python3 "${TREE_MANIFEST}" "${destination}" > "${destination_manifest}" \
      || ! cmp -s -- "${source_manifest}" "${destination_manifest}"; then
      rm -f -- "${source_manifest}" "${destination_manifest}"
      if [ "${RESTORE_MODE}" = 1 ]; then
        rm -f -- "${source_manifest}" "${destination_manifest}"
        echo "storage-box: restore mode preserved the existing remote ${name} tree"
        return
      fi
      rm -f -- "${source_manifest}" "${destination_manifest}"
      fail "remote ${name} tree differs from local data; both copies were preserved"
    fi
    rm -f -- "${source_manifest}" "${destination_manifest}"
    echo "storage-box: ${name} already matches its retained local copy"
    return
  fi
  stage="$(mktemp -d "${STORAGE_MOUNT}/.vapor-migrate-${name}.XXXXXXXX")"
  if ! cp -R -- "${source}/." "${stage}/" \
    || ! python3 "${TREE_MANIFEST}" "${stage}" > "${destination_manifest}" \
    || ! cmp -s -- "${source_manifest}" "${destination_manifest}"; then
    rm -rf -- "${stage}" || true
    rm -f -- "${source_manifest}" "${destination_manifest}"
    fail "remote ${name} copy verification failed; local source is unchanged"
  fi
  if ! mv -T -- "${stage}" "${destination}"; then
    rm -rf -- "${stage}" || true
    rm -f -- "${source_manifest}" "${destination_manifest}"
    fail "remote ${name} promotion failed; local source is unchanged"
  fi
  rm -f -- "${source_manifest}" "${destination_manifest}"
  echo "storage-box: migrated and verified ${name}; retained ${source}"
}

if [ -e "${MIGRATION_STATE}" ] || [ -L "${MIGRATION_STATE}" ]; then
  [ -f "${MIGRATION_STATE}" ] && [ ! -L "${MIGRATION_STATE}" ] \
    && [ "$(stat -c '%u:%a' -- "${MIGRATION_STATE}")" = "0:600" ] \
    || fail "storage migration record is unsafe; refusing to re-run migration"
  if ! python3 - "${MIGRATION_STATE}" "${STORAGE_HOST}" "${STORAGE_SHARE}" "${STORAGE_MOUNT}" \
    "${ARTIFACT_ROOT}" "${BUILD_CACHE_ROOT}" <<'PY'
import json
import sys
from pathlib import Path

path, host, share, mount, artifact, cache = sys.argv[1:]
try:
    record = json.loads(Path(path).read_text(encoding="utf-8"))
except (OSError, UnicodeError, json.JSONDecodeError):
    raise SystemExit(1)
expected = {
    "schema_version": 1,
    "host": host,
    "share": share,
    "mount": mount,
    "artifact_root": artifact,
    "build_cache_root": cache,
}
raise SystemExit(0 if record == expected else 1)
PY
  then
    fail "storage migration record does not match the configured Storage Box"
  fi
  if [ ! -d "${ARTIFACT_ROOT}" ] || [ ! -d "${BUILD_CACHE_ROOT}" ]; then
    [ "${RESTORE_MODE}" = 1 ] || fail "a previously initialized Storage Box service root is missing"
    [ -d "${ARTIFACT_ROOT}" ] || migrate_tree artifact "${VAPOR_STATE_ROOT}/updates" "${ARTIFACT_ROOT}"
    [ -d "${BUILD_CACHE_ROOT}" ] || migrate_tree build-cache "${VAPOR_STATE_ROOT}/build-cache" "${BUILD_CACHE_ROOT}"
  fi
  echo "storage-box: verified the existing one-time migration record"
else
  if [ "${RESTORE_MODE}" = 0 ]; then
    MIGRATION_SERVICE_STARTED=1
    for service in vapor-artifact.service vapor-build-cache.service; do
      if systemctl is-active --quiet "${service}"; then
        MIGRATION_SERVICES_WERE_ACTIVE+=("${service}")
        systemctl stop "${service}"
      fi
    done
  fi
  migrate_tree artifact "${VAPOR_STATE_ROOT}/updates" "${ARTIFACT_ROOT}"
  migrate_tree build-cache "${VAPOR_STATE_ROOT}/build-cache" "${BUILD_CACHE_ROOT}"
  marker_tmp="$(mktemp "${VAPOR_CONFIG_DIR}/.storage-box.state.XXXXXX")"
  python3 - "${marker_tmp}" "${STORAGE_HOST}" "${STORAGE_SHARE}" "${STORAGE_MOUNT}" \
    "${ARTIFACT_ROOT}" "${BUILD_CACHE_ROOT}" <<'PY'
import json
import sys

path, host, share, mount, artifact, cache = sys.argv[1:]
record = {
    "schema_version": 1,
    "host": host,
    "share": share,
    "mount": mount,
    "artifact_root": artifact,
    "build_cache_root": cache,
}
with open(path, "w", encoding="utf-8", newline="\n") as output:
    json.dump(record, output, sort_keys=True, separators=(",", ":"))
    output.write("\n")
PY
  chown root:root "${marker_tmp}"
  chmod 0600 "${marker_tmp}"
  mv -f -- "${marker_tmp}" "${MIGRATION_STATE}"
fi
require_vapor_storage_root "${ARTIFACT_ROOT}" artifact
require_vapor_storage_root "${BUILD_CACHE_ROOT}" build-cache
runuser -u "${VAPOR_USER}" -- test -w "${ARTIFACT_ROOT}" || fail "Artifact root is not writable by ${VAPOR_USER}"
runuser -u "${VAPOR_USER}" -- test -w "${BUILD_CACHE_ROOT}" || fail "Build Cache root is not writable by ${VAPOR_USER}"

echo "storage-box: mounted and verified ${expected_source} at ${STORAGE_MOUNT}"
