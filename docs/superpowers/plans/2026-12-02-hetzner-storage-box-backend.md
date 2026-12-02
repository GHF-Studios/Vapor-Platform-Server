# Hetzner Storage Box backend Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Store Vapor Artifact releases and Build Cache snapshots on the private Hetzner Storage Box CIFS mount while preserving existing service APIs and fail-closed behavior.

**Architecture:** Platform deployment owns CIFS package, the canonical root-only credentials file, a required systemd mount at `/srv/vapor-storage`, and migration into distinct Artifact and Build Cache roots. The two services remain independent and keep their current HTTPS APIs; recovery archives omit both bulk trees and reattach the same Storage Box before service activation.

**Tech Stack:** Bash deployment/recovery scripts, systemd mount and service units, CIFS (`cifs-utils`), Python unittest deployment contracts.

**Spec:** `docs/superpowers/specs/2026-12-02-hetzner-storage-box-backend-design.md`

## Global Constraints

- Mount `//u736941.your-storagebox.de/backup` at `/srv/vapor-storage` using SMB/CIFS and a root-owned `/etc/vapor-server/storage-box.credentials` file with mode `0600`.
- Store Artifact state under `/srv/vapor-storage/artifact` and Build Cache state under `/srv/vapor-storage/build-cache`.
- Keep existing HTTPS routes, service binaries, APIs, signing, and public URLs unchanged.
- If the share is absent, services and release publication must fail instead of writing to the local mountpoint.
- CIFS requests must return I/O errors promptly during disconnect; avoid hard-mount waits.
- Copy and verify current local data before switching service roots; retain old local copies until remote-backed health and recovery/export checks succeed.
- Keep Storage Box credentials out of Git, CI, and chat; clients and CI continue using HTTPS only.
- Hourly and full VPS archives omit Artifact and Build Cache bulk payloads to avoid duplicating them on the capacity-limited VPS; full recovery declares the same Storage Box as required external state.

## Review Focus

- Missing mountpoint or failed mount: deploy, publisher, and both services cannot write to the VPS root disk.
- CIFS disconnect during staged upload: operation returns an I/O failure and leaves no authoritative pointer.
- Existing release tree and channel pointers: migration preserves every file and digest before switching roots.
- Recovery host without `cifs-utils` or credentials: recovery remains staged and public services stay stopped.
- SMB metadata/rename semantics: publication remains atomic on the remote share; exercise Artifact and Build Cache independently.

---

### Task 1: Mount provisioning and data-root migration

**Files:**
- Create: `deploy/scripts/configure-storage-box.sh`
- Create: `deploy/systemd/srv-vapor\\x2dstorage.mount`
- Modify: `deploy/scripts/bootstrap-ubuntu.sh`
- Modify: `deploy/scripts/deploy.sh`
- Test: `deploy/tests/test_storage_box_mount.py`

**Interfaces:**
- `configure-storage-box.sh` accepts no secret arguments; it requires the pre-provisioned credentials file, installs the static mount unit, reloads systemd, mounts the share, verifies its source/type, and creates the two service roots.
- Deployment can override the SMB endpoint through root-owned host configuration. The credentials file is fixed at `/etc/vapor-server/storage-box.credentials`; mountpoint and service roots remain canonical at `/srv/vapor-storage`, `/srv/vapor-storage/artifact`, and `/srv/vapor-storage/build-cache`.

- [ ] Record the initial failing contract-test run; implementation was already underway when this plan was consolidated.
- [x] Implement the mount setup script and systemd mount unit; quote/escape systemd mount-unit path and CIFS option values safely.
- [x] Add `cifs-utils` to Ubuntu bootstrap and call mount configuration before creating or moving remote service data.
- [x] Implement an idempotent, non-destructive migration that copies existing `updates/` and `build-cache/` into staging on the mounted filesystem, verifies file counts and SHA-256 digests, then promotes only when destination is absent or already identical; keep local source trees untouched.
- [x] Run the focused unittest and `bash -n` for changed shell scripts; expect all checks to pass.

### Task 2: Service roots and fail-closed publication

**Files:**
- Modify: `deploy/scripts/deploy.sh`
- Modify: `deploy/scripts/publish-vapor-release-bundle.sh`
- Modify: `deploy/scripts/vapor-release-publish-receiver.sh`
- Modify: `deploy/systemd/vapor-artifact.service`
- Modify: `deploy/systemd/vapor-build-cache.service`
- Modify: `deploy/tests/test_deployment_scope.py`
- Test: `deploy/tests/test_storage_box_mount.py`

**Interfaces:**
- `VAPOR_UPDATES_ROOT` defaults to `/srv/vapor-storage/artifact`.
- `VAPOR_BUILD_CACHE_ROOT` defaults to `/srv/vapor-storage/build-cache`.
- Shared host settings define `VAPOR_STORAGE_MOUNT`, `VAPOR_STORAGE_CREDENTIALS`, and the two roots; service env files receive resolved paths.

- [ ] Record the initial failing contract-test run; implementation was already underway when this plan was consolidated.
- [x] Update deployment configuration, service unit dependencies, and `ReadWritePaths` so service startup is ordered after a verified mount and fails when it is absent.
- [x] Add a publisher guard requiring the configured root to resolve beneath the verified CIFS mount before any staging directory is created.
- [x] Run focused tests plus `bash -n` on changed scripts; expect all pass.

### Task 3: Backup and recovery ownership

**Files:**
- Modify: `deploy/scripts/export-state.sh`
- Modify: `deploy/scripts/export-state-only.sh`
- Modify: `deploy/scripts/restore-state-only.sh`
- Modify: `deploy/scripts/recover-fresh-host.sh`
- Modify: `deploy/scripts/restore-state.sh`
- Modify: `deploy/scripts/state-bundle-validate.py`
- Modify: `deploy/systemd/vapor-state-export.service`
- Modify: `deploy/systemd/vapor-state-only-export.service`
- Test: relevant `deploy/tests/test_state_only_restore_contract.py`, `test_state_bundle_validation.py`, `test_recovery_activation_order.py`, and `test_storage_box_mount.py`

- [ ] Record the initial failing contract-test run; implementation was already underway when this plan was consolidated.
- [x] Keep Artifact and Build Cache payloads canonical on the Storage Box instead of duplicating them into hourly VPS archives; full bundles record the external mount dependency while older archives remain accepted.
- [x] Serialize Artifact publication, initial migration, and legacy Artifact restore through one host lock; state-only export no longer races publication because it excludes the external payload.
- [x] Enforce the canonical root-only credentials path so backup exclusion and recovery preservation cannot diverge through a custom filename.
- [x] Update fresh-host and restore scripts to install CIFS support and configure the mount from operator-provided host credentials before restoring or activating Artifact/Build Cache services; never bundle the SMB password.
- [x] Run affected recovery/export tests; expect all pass.

### Task 4: Host integration and storage-path validation

**Files:**
- Modify: `deploy/scripts/health-check.sh`
- Modify: `deploy/scripts/deploy.sh`
- Modify: `deploy/scripts/configure-storage-box.sh`
- Test: `deploy/tests/test_storage_box_mount.py`

- [x] Add tests for source/type verification and a non-destructive mount-backed write/read/rename probe.
- [x] Run the focused test and shell syntax checks.
- [ ] On the VPS, verify `/srv/vapor-storage` is CIFS-backed, credentials are root-owned mode `0600`, and both service roots are writable by `vapor`.
- [ ] Deploy the platform change only after verifying the existing Artifact and Build Cache trees match their migrated copies.
- [ ] Verify missing-mount failure, mount interruption returns promptly, Artifact publication, Build Cache upload/read, existing HTTPS health routes, and state export inclusion/exclusion.
- [ ] Rerun Vapor-Client CI only after all live storage checks pass; preserve its existing HTTPS publishing path.
