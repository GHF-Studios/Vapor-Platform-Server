#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"

VAPOR_CLI="${VAPOR_CLI:-vapor}"

PACKAGES=(
  .
  Vapor-Homepage-Server
  Vapor-Docs-Server
  Vapor-Identity-Server
  Vapor-Diagnostics-Server
  Vapor-Registry-Server
  Vapor-Artifact-Server
  Vapor-Build-Cache-Server
)

echo "test: shell syntax"
bash -n "${SCRIPT_DIR}"/*.sh

echo "test: Python helper syntax"
python3 -m py_compile \
  "${SCRIPT_DIR}/state-bundle-validate.py" \
  "${SCRIPT_DIR}/snapshot-state-databases.py" \
  "${SCRIPT_DIR}/validate-state-databases.py" \
  "${SCRIPT_DIR}/recovery_bundle_metadata.py" \
  "${SCRIPT_DIR}/plan_recovery_retention.py" \
  "${SCRIPT_DIR}/restore_host_preflight.py" \
  "${SCRIPT_DIR}/deploy-request-queue.py" \
  "${SCRIPT_DIR}/verify-deploy-source.py" \
  "${SCRIPT_DIR}/service_deploy_map.py" \
  "${SCRIPT_DIR}/deployed_source_manifest.py" \
  "${SCRIPT_DIR}/operation_history.py" \
  "${SCRIPT_DIR}/record_owner_usb_sync.py" \
  "${SCRIPT_DIR}/record_owner_state_usb_sync.py" \
  "${SCRIPT_DIR}/state_only_recovery_marker.py" \
  "${SCRIPT_DIR}/render-caddyfile.py" \
  "${SCRIPT_DIR}/deploy-service.py"
rm -rf -- "${SCRIPT_DIR}/__pycache__"

if [ -f "${REPO_ROOT}/Atlas/tools/atlas.py" ]; then
  echo "test: Atlas source and static site build"
  python3 "${REPO_ROOT}/Atlas/tools/atlas.py" validate --root "${REPO_ROOT}/Atlas"
  ATLAS_TEST_OUTPUT="$(mktemp -d)"
  trap 'rm -rf -- "${ATLAS_TEST_OUTPUT}"' EXIT
  python3 "${REPO_ROOT}/Atlas/tools/atlas.py" build \
    --root "${REPO_ROOT}/Atlas" \
    --output "${ATLAS_TEST_OUTPUT}" \
    --base-url /atlas/ \
    --source-revision test
  test -s "${ATLAS_TEST_OUTPUT}/index.html"
  test -s "${ATLAS_TEST_OUTPUT}/atlas.json"
  rm -rf -- "${ATLAS_TEST_OUTPUT}"
  trap - EXIT
else
  echo "test: Atlas documentation source"
  test -s "${REPO_ROOT}/Atlas/README.md"
  test -s "${REPO_ROOT}/Atlas/TABLE_OF_CONTENTS.md"
  python3 - "${REPO_ROOT}/Atlas" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
entrypoints = (root / "README.md", root / "TABLE_OF_CONTENTS.md")
link_pattern = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
missing = []
for source in entrypoints:
    for destination in link_pattern.findall(source.read_text(encoding="utf-8")):
        destination = destination.strip().split("#", 1)[0]
        if not destination or "://" in destination or destination.startswith("mailto:"):
            continue
        if not (source.parent / destination).resolve().is_file():
            missing.append(f"{source.relative_to(root)} -> {destination}")
if missing:
    raise SystemExit("Atlas entrypoint contains missing local links:\n  " + "\n  ".join(missing))
PY
fi

echo "test: state-bundle validator"
python3 -m unittest discover   -s "${REPO_ROOT}/deploy/tests"   -p 'test_*.py'

for package in "${PACKAGES[@]}"; do
  echo "test: ${package}"

  "${VAPOR_CLI}" sdk \
    --workspace "${REPO_ROOT}/${package}" \
    test
done

echo "test: all Vapor Platform Server checks passed"
