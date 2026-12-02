# Deployment

`deploy/` contains the reproducible server deployment material for the current
single-VPS vertical slice.

Current baseline:

- Ubuntu 26.04 LTS;
- no Plesk;
- Caddy reverse proxy and HTTPS;
- systemd service units;
- SQLite-backed identity state;
- exact-revision deployment from `Vapor-Platform-Server`, approved through the
  authenticated admin UI or the root-only operator command below;
- mutable service state under `/var/lib/vapor-server`;
- Artifact releases and Build Cache snapshots on the private Hetzner Storage Box,
  mounted at `/srv/vapor-storage`;
- service env files under `/etc/vapor-server`;
- source checkout under `/opt/vapor-platform-server`.
- independent service processes behind one shared Platform admin gateway.

No secrets belong in this repository. The bootstrap script creates server-local
admin tokens in `/etc/vapor-server/*.env` when those files do not already exist.

Before first bootstrap or deployment, create
`/etc/vapor-server/storage-box.credentials` on the host as a root-owned `0600`
file with `username=u736941` and the Storage Box SMB password on a `password=`
line. Do not put this file in Git or a CI secret. Bootstrap installs
`cifs-utils`, creates and enables the encrypted SMB mount at
`/srv/vapor-storage`, and copies any existing Artifact and Build Cache trees to
`artifact/` and `build-cache/` on the share. It compares content manifests
before promoting copies and retains the original local trees. A root-only
migration record prevents stale local copies from overwriting later remote
changes. If the mount or credentials are unavailable, Artifact and Build Cache
stay stopped; they never fall back to VPS-local storage. Their existing HTTPS
APIs remain unchanged. The CIFS mount uses soft I/O failure behavior so a
Storage Box outage returns errors to a request instead of waiting indefinitely.
Hourly exports intentionally do not duplicate Artifact or Build Cache payloads
onto the VPS disk. Full recovery archives record that the same Storage Box must
be reattached; they are not an independent backup of its contents.

## First-run outline

After DNS points `vapor.ghf-studios.site` at the VPS, run the explicit
first-install bootstrap once. Normal updates then require a CI request and a
root approval in the Operations dashboard:

```bash
sudo deploy/scripts/bootstrap-ubuntu.sh
sudo deploy/scripts/deploy.sh --bootstrap
```

The scripts are intended to be idempotent, but they are still real server
operations: package installation, system user creation, systemd unit
installation, Caddy configuration, initial source checkout, service build, and
service restart. `--bootstrap` is accepted only when the deployment checkout is
empty. It is an explicit first-install/migration action; updates use approvals.

Before DNS is active, a temporary HTTP-only fallback can be rendered by setting
`VAPOR_HTTP_FALLBACK_HOST` when installing Caddy or running `deploy.sh`. This is
for smoke testing only; the intended public endpoint remains
`https://vapor.ghf-studios.site/` after DNS and certificate issuance work.

## Optional dedicated admin hostname

`VAPOR_ADMIN_DOMAIN` is an optional, distinct HTTPS hostname for the shared
admin workbench and Identity browser session. Leave it unset to keep the
current single-host routes. To enable isolation, first create an `A`/`AAAA`
record for the admin hostname pointing to this VPS, then set
`VAPOR_ADMIN_DOMAIN=admin.vapor.ghf-studios.site` in the root-owned
`/etc/vapor-server/platform.env` and run the normal approved Platform deploy.
The deploy validates the hostname, configures Identity's canonical browser
origin to `https://<admin-host>`, and installs a Caddy config only after Caddy
validates the candidate.

With the setting present, public account routes (`/login`, `/logout`, and the
Project dashboard) remain on the public hostname. Root operator sign-in moves
to `/operator/login` on the admin hostname; public `/operator/*`, `/admin`,
`/cli/ssh/*`, and privileged APIs are kept off the public host. The admin host
serves the root dashboard, operator Identity routes, and its separate terminal
route. Identity uses distinct host-only cookies and callback origins for public
accounts and root operators; neither cookie has a `Domain` attribute. Verify
DNS, HTTPS certificates, both login callbacks, Project pages, admin pages, and
rejected cross-host routes before enabling any emergency-console feature. The
console remains separately disabled by default.

## Scripts

- `scripts/bootstrap-ubuntu.sh`: install OS packages, create users/directories,
  and create server-local env files.
- `scripts/deploy.sh`: perform the explicit first bootstrap or deploy one exact
  revision after verifying the worker's SQLite claim. It publishes Atlas and
  builds/restarts each independently runnable service. It writes a safe
  latest-result record under
  `${VAPOR_STATE_ROOT}/operations/`.
- `scripts/configure-storage-box.sh`: install and verify the host's SMB mount,
  migrate legacy Artifact and Build Cache trees by verified staged copies, and
  fail closed when the share is missing or points somewhere unexpected. Use
  `--preflight` during recovery before services are quiesced; `--restore` is
  reserved for the post-restore activation sequence.
- `scripts/deploy-service.py`: deploy one approved, allowlisted target in
  services mode. The request pins the complete Platform composition; the
  worker builds only the selected package from an isolated temporary clone,
  initializes only that target submodule, and leaves the canonical checkout
  and its submodule metadata unchanged. Daemon targets replace one
  `root:vapor` executable, stop/start only its unit, and run fixed health
  checks. Atlas swaps its static `current` release link and checks the public
  route without restarting daemons. Failed updates restore the selected target
  and its manifest; incomplete rollback preserves its recovery copy. Small
  mutable service state is snapshotted with ownership and modes retained.
  Artifact releases and Build Cache target archives are immutable, so a
  binary-only update preserves those payload trees in place rather than
  copying potentially multi-gigabyte outputs.
- `scripts/service_deploy_map.py`: closed target map for packages, executables,
  units, state policies, and public/loopback health routes. Target values come
  from the approved request; paths and operations come only from this map.
- `scripts/deployed_source_manifest.py`: atomically records each live target's
  Platform composition and pinned service revision under
  `${VAPOR_STATE_ROOT}/operations/deployed-sources.json`; full deployments
  refresh the complete map and scoped deployments update only their target.
- `scripts/run-approved-deploy.sh`: atomically claim one approved, unexpired
  request, verify its immutable root tree and every submodule gitlink, check the
  commit remains reachable from the protected branch, verify the exact
  first-party submodule source URLs, and require the request to name the
  current protected `main` head before invoking the fixed deployment script.
  This prevents an old approved or retried request from rolling the host back.
  Requests are reviewed and claimed in creation order; a queued request stays
  queued while it waits for the global deploy lock, and each completed worker
  wakes the next approved request in that order.
- `scripts/deploy-atlas.sh`: validate and atomically publish the Atlas commit
  pinned by the approved root revision under `/srv/vapor-web/atlas`, separately
  from Docs.
- `scripts/install-approved-operations.sh`: install request-specific deploy
  units and remove the retired periodic deploy timer.
- `scripts/install-platform-ops.sh`: install the fixed root operation helper,
  SSH wrappers, and the isolated temporary-account SSH policy.
- `scripts/install-emergency-console.sh`: optional Linux preparation
  for a browser-based root shell. It requires an exact, reviewed ttyd release
  version at `/usr/bin/ttyd`, then installs a dedicated unenabled systemd unit
  and fixed shell wrapper; it does not install ttyd, verify binary provenance,
  start the unit, or enable it. The version allowlist must be updated only
  after the binary's source and release are reviewed. The root operation helper
  repeats the exact-version gate on every session start, including on hosts
  where the unit was installed outside this script.
  Upstream's latest release is still 1.7.7 and has an unresolved
  empty-WebSocket-frame crash report, so no version is currently approved and
  setup intentionally fails closed until a fixed release is reviewed.
  The host's root-owned `/etc/vapor-server/platform.env` must opt in
  with `VAPOR_EMERGENCY_CONSOLE_ENABLED=1`, and Caddy must be updated from the
  same release. The root-only Emergency Console page then has a separate
  enable switch and issues one 20-minute, one-connection grant at a time.
  Every terminal request is checked by Platform and Identity before reaching
  ttyd over its private Unix socket. This remains equivalent to root SSH and
  is disabled by default; Identity currently has no recent-authentication or
  second-factor signal. Do not enable it on a host unless that limitation is
  acceptable. The terminal wrapper disables shell history, applies a 10-minute
  idle timeout, and systemd enforces a 20-minute hard lifetime. See
  `docs/superpowers/specs/2026-11-08-emergency-console-design.md` for the full
  boundary and limitations.
- `scripts/report-cutover-preflight.sh`: upload a short-lived, secret-free
  report of the active VPS source revision, relevant service states, path
  metadata, and expected route status codes. It does not change host state.
- `scripts/remove-platform-ssh-access.sh`: disable new temporary SSH grants and
  remove only this feature's SSH policy after every grant is revoked or expired;
  the shared deploy-operation helper stays installed.
- `scripts/install-auto-deploy.sh`: retained as a guard that rejects the
  retired timer-based path.
- `scripts/install-state-backup.sh`: install a systemd timer that periodically
  runs `export-state.sh`.
- `scripts/harden-vps.sh`: make SSH key-only explicit and enable UFW for
  SSH/HTTP/HTTPS.
- `scripts/configure-identity-auth.sh`: update server-local identity provider
  configuration in `/etc/vapor-server/identity.env` without committing secrets,
  including GitHub browser OAuth credentials and public redirect origin.
- `scripts/configure-authorization.sh`: create or reconcile separate
  server-local Identity authorization tokens for Platform, Registry, Artifact,
  and Build Cache, plus a separate Build Cache orchestrator token. Values are
  written only to protected env files and never printed.
- `scripts/grant-identity-role.sh`: grant `root` or `content-developer` to an
  already linked Steam+GitHub developer/root profile by requiring both SteamID64
  and GitHub login, using the server-local identity admin token for bootstrap
  or emergency operator use.
- `scripts/export-state.sh`: create the retained legacy full-platform archive
- `scripts/export-state-only.sh`: create a separately indexed archive of the
  explicitly allowlisted service state, without host configuration or secrets
- `scripts/backup-state-only-to-usb.ps1`: copy and verify state-only generations
  to the owner-controlled USB without pruning the legacy archive set
  under `/var/backups/vapor-server`. The state-only schema contains allowlisted
  service state only: no `/etc/vapor-server` configuration, credentials, host
  routing files, source pins, Artifact releases, or Build Cache payloads. An
  atomic latest pointer is published only after validation and SHA-256
  calculation.
- `scripts/backup-to-usb.ps1`: pull unseen completed archives to an explicitly
  selected USB directory over the owner's existing SSH key. The script
  verifies SHA-256 before retaining a copy, rechecks every indexed generation
  on every run, repairs damaged indexed copies from the VPS, and can catch up
  after missed runs. A per-destination Windows mutex prevents a scheduled run and a
  manual catch-up from deleting or replacing each other's in-progress files.
  `-MaxStoredBytes` defaults to 100 GiB and bounds archive payload bytes; it
  accepts 1 MiB through 120 GiB. The current archive is never pruned, and
  unverified/manual archives are preserved; if they leave no room for the
  current archive, sync fails before deleting verified history. The report's
  `retained_archive_payload_bytes` excludes sidecars, extracted kits, and other
  USB contents.
  `deploy/tests/test_backup_to_usb.ps1` exercises catch-up, pointer rejection,
  corrupt downloads, byte-budget pruning/refusal, and overlapping runs using
  local fixtures. VPS checksums detect corruption, not a compromised VPS
  replacing both the archive and index.
  For new archives, it also verifies and extracts the source-pinned recovery
  kit into `Recovery-Kit/<root-commit>/`, then atomically writes
  `Recovery-Kit/latest.json`. Its report marks when an older archive has no
  embedded kit. The kit contains the exact fresh-host entrypoint, its bootstrap
  metadata reader, matching checksums, and concise run instructions.
- `scripts/install-usb-backup-task.ps1`: register an hourly current-user
  Task Scheduler job plus a logon catch-up trigger once the USB and SSH key
  paths are known. The job runs while that Windows account is signed in;
  missed hourly generations are fetched from the VPS index when the drive is
  mounted. The installer uses the inbox Windows PowerShell 5.1 executable,
  not the transient PowerShell runtime that happened to launch the installer.
  Its hourly repetition is attached to a daily trigger using the Task Scheduler
  CIM schema because the Windows ScheduledTasks cmdlet on the supported host
  does not expose repetition parameters on `New-ScheduledTaskTrigger`.
- Example from a Windows checkout (use the actual drive letter and existing
  root SSH identity):

  ```powershell
  .\deploy\scripts\install-usb-backup-task.ps1 -Server vapor.ghf-studios.site -SshKey "$HOME\.ssh\id_ed25519" -UsbPath 'E:\VaporRecovery'
  ```

  This copies the current sync script to `%LOCALAPPDATA%\Vapor\Recovery` and
  registers a per-user task; it does not create or copy a private key. Rerun the
  installer after updating the checkout to refresh that copy. The first run
  requires a trusted OpenSSH `known_hosts` entry for the VPS and an SSH identity
  available without an interactive passphrase prompt. Run `backup-to-usb.ps1`
  directly with the same arguments for immediate or manual catch-up; the task
  runs hourly while the account is signed in. `scripts/usb_backup_task.ps1`
  contains the trigger and executable-path helpers and is tested by
  `deploy/tests/test_usb_backup_task.ps1`.
- `scripts/restore-state.sh`: restore a full-platform bundle onto a bootstrapped
  server with the exact clean Platform and submodule revisions recorded in the
  bundle and the service binaries already built from them; requires `--yes`,
  stages prior state/configuration, and attempts rollback before restarting
  services if restore fails. It rejects managed host symlinks it cannot safely
  roll back and uses a unique pre-restore directory. It does not bootstrap a
  fresh OS or build binaries.
  A clean-host drill is still required before calling this a proven recovery
  path.
- `scripts/recover-fresh-host.sh`: guarded fresh-host coordinator for supported
  Ubuntu x86_64 hosts. It checks the owner-held kit and validates the USB
  bundle before package changes, then checks it again against the exact
  source/submodule pins. The base host must supply Python 3.11+; otherwise
  preflight stops without package changes. Internal checksums detect
  corruption but do not authenticate a replaced kit; run only the kit from
  your trusted recovery copy. It checks that the Vapor
  install/state/config paths are empty, installs the recorded Rust/Cargo
  toolchain, builds and stages the pinned runtime with
  package/service activation held back, restores the bundle, then activates
  restored units and checks configured Steam/GitHub/dashboard readiness.
  Run as root with `--bundle PATH --yes`. It refuses existing Vapor
  data/configuration on a new run; if interrupted after it creates its recovery
  marker, rerun with `--resume` and the same bundle. It requires the bundle to
  contain a current exact toolchain observation and validates the archive with
  the validator from its pinned source commit. After restoring, it leaves the
  site running but keeps a recovery marker until the owner signs in with Steam
  and GitHub and verifies the owner dashboard; then rerun with
  `--resume --confirm-provider-checks`. Exit code `3` means the restore is
  complete and waiting for those owner checks. The Windows sync places the
  matching entrypoint, metadata reader, archive validator, and both validator
  dependencies (`deployed_source_manifest.py` and `service_deploy_map.py`) in
  `Recovery-Kit/<root-commit>/`, alongside its README and file checksums; use
  that kit folder and archive together. Older complete kits
  remain usable but report that they lack the newer pre-package validation
  step. A failed post-restore recovery
  disables and stops the newly deployed Vapor services, the export timer, and
  Caddy, and preserves its marker for review. This
  source path has not yet been exercised on a clean VPS; a successful local
  test is not a recovery drill.

The Windows sync script refuses destinations not reported as removable unless
`-AllowFixedDrive` is supplied after confirming the USB volume. It verifies the
SSH host through the existing OpenSSH known-host record, downloads into a
temporary directory, checks byte count and SHA-256, then renames the bundle into
the recovery folder. The USB archive is intentionally plaintext and contains
server credentials; keep the drive physically controlled. The sync follows the
explicit latest-generation pointer and checks it against the archive index; it
does not infer recency from a timestamp/hash filename. It rehashes every
indexed copy each run and repairs damaged indexed copies from the VPS before
replacing them. Before deleting any generation for capacity, it requires the
full indexed set to have passed verification and removes only the oldest
candidate whose payload digest matches the current VPS index.
Unknown, stale, or damaged files count against capacity and are left untouched;
if they prevent safe pruning, the sync stops. The report distinguishes copies
hashed this run from archive files merely retained on the drive.
- `scripts/install-systemd.sh`: install/enable the independent app
  services and Platform admin gateway.
- Platform's request database lives at
  `${VAPOR_STATE_ROOT}/platform/platform.sqlite3` and is included in recovery
  bundles.
- Platform runs as the shared admin gateway on
  port 7110. It serves its own pages and forwards only fixed service-owned
  admin page prefixes; each owner service still checks the session/capability
  and owns mutations/audit. The deployment builds and installs
  this gateway alongside the independently deployed services. The gateway
  source change is not live until an approved deployment installs it.
- `systemd/vapor-artifact.service`: independently runnable immutable release
  delivery service. Its release data is owned at
  `/srv/vapor-storage/artifact` on the Storage Box.
- `systemd/vapor-build-cache.service`: independently runnable target snapshot
  service; snapshots live under `/srv/vapor-storage/build-cache` on the Storage
  Box. A missing mount binds both services to the unavailable mount and prevents
  local-path fallback.
- `docs/vapor-build-snapshot-contract.md`: contract for one signed rolling
  compiler snapshot per locked target. An optional second VPS may build
  candidates; the local path remains available when no worker exists. This
  server currently composes and administers Build Cache but does not yet create
  snapshots.
- `scripts/install-caddy.sh`: render/install the Caddy config.
- `caddy/Caddyfile.template`: the supported path-routing topology.
- `scripts/health-check.sh`: check local service health endpoints.
- `scripts/public-http-check.sh`: check public HTTP routes before DNS/HTTPS is
  ready.
- `scripts/smoke-identity-auth.sh`: exercise the identity auth-attempt flow,
  including GitHub Device Flow and optional Steam ticket/root bootstrap.
- `scripts/smoke-docs-upload.sh`: upload a placeholder docs page through the
  token-protected docs endpoint.
- `scripts/smoke-diagnostics.sh`: upload a diagnostics smoke run and verify
  obvious secret redaction.
- `scripts/build-vapor-client-docs-bundle.sh`: build a curated Vapor docs tar.gz
  bundle from a local Vapor Client checkout.
- `scripts/upload-docs-via-http.sh`: upload a docs bundle to the public docs
  route, such as `http://82.165.77.104/docs` before DNS is ready.
- `scripts/upload-docs-via-ssh.sh`: stages a public docs bundle over SCP, then
  prompts for VPS sudo access and posts from the VPS to its local docs service.
  The docs admin token stays in the server's root-readable configuration.
- `scripts/deploy-vapor-client-docs.sh`: build and deploy the curated docs bundle
  in one operator command.

## Temporary SSH operator workflow

The installed `/usr/local/libexec/vapor-platform-ops` helper exposes a closed,
root-only local operator interface. Web operations reach it over the
root-owned `/run/vapor-platform-ops.sock`, mode `0660` and group `vapor`, with
one systemd service instance per bounded JSON request. The Platform web
process keeps `NoNewPrivileges=true`; it never invokes `sudo` to reach the
helper. The helper never prints the stored public key and requires a real
terminal for every human CLI mutation:

```text
sudo /usr/local/libexec/vapor-platform-ops ssh list
sudo /usr/local/libexec/vapor-platform-ops ssh show <request-id>
sudo /usr/local/libexec/vapor-platform-ops ssh verify <request-id>
sudo /usr/local/libexec/vapor-platform-ops ssh grant <request-id> --capability vapor_deploy --capability vapor_service_control --duration 8h
sudo /usr/local/libexec/vapor-platform-ops ssh revoke <request-id>
sudo /usr/local/libexec/vapor-platform-ops ssh reconfigure <request-id>
```

Grant prints the fingerprint, purpose, requested and selected scope, and expiry;
the operator must type the fingerprint exactly. `host_admin` is exclusive and
requires a second `UNRESTRICTED ROOT` confirmation. It provisions a request-
specific account with unrestricted sudo; connect as the displayed temporary
account and use `sudo -i` for a root shell. It does not grant `root@host` SSH.
Each short-lived helper instance keeps `ProtectSystem=strict` and has `/etc`
writable in its own filesystem namespace because `useradd` must create
dynamically named temporary and lock files beside the account databases. The
long-running Platform service remains unprivileged and does not receive this
write access.
Revoke requires typing
`YES`. Reconfigure explains the revoke-and-new-request process and makes no
change. `verify` is read-only and compares an active grant with its managed
account, authorized key, sudo policy, and expiry timer; it never prints key
material. Local mutations appear as `local-root` in the SSH audit trail; web
approvals remain attributed to the Identity profile.

## Root-operated deployment approval

During pre-alpha, an owner with an already trusted root SSH key can approve a
specific CI deployment without routing the click through the web session. This
does not enable automatic approval of pushes. It accepts only one unexpired
pending request whose immutable body and indexed fields agree, whose source is
the official Platform repository's `main` branch, and whose requested commit
matches the full SHA supplied by the operator. The approval is recorded as a
local root decision (`decided_by_profile_id` remains empty) with the supplied
reason. Dispatch starts only the fixed request-scoped systemd worker; it does
not accept a shell command, executable, or unit name from the caller.

After deploying a revision containing this command, run it over root SSH:

```bash
python3 /opt/vapor-platform-server/deploy/scripts/deploy-request-queue.py \
  --database /var/lib/vapor-server/platform/platform.sqlite3 \
  approve-and-queue --id <request-uuid> --commit <full-40-character-sha> \
  --reason "owner-authorized pre-alpha deploy"
```

The command is intentionally root-only and is not exposed to the Platform web
process. A failed systemd queue attempt leaves the approval recorded and marks
dispatch retryable; inspect the request and worker state before retrying. This
is an explicit pre-alpha owner operation, not a substitute for user-facing
authorization or future multi-operator policy.

The web approvals page and the root helper both refuse to approve a newer
request while an older open request remains. The worker independently enforces
the order, so UI sorting is not a safety boundary. An approved revision that
is no longer the current protected `main` head is closed before deployment; a
newer main commit already contains its ancestors, so replaying the older
snapshot would only risk replacing newer live code.

For recovery from pre-alpha queue clutter, the same root-only helper can close
one exact failed dispatch or reject one exact superseded pending request. Both
commands require the current request version and a reason. A failed dispatch
can be closed only while it is still `approved` with `dispatch_state=failed`;
uncertain or queued work is never retired. A pending request is rejected only
when it belongs to this repository's `main`, is unexpired, and its commit is
not the current GitHub `main` revision.

```bash
python3 /opt/vapor-platform-server/deploy/scripts/deploy-request-queue.py \
  --database /var/lib/vapor-server/platform/platform.sqlite3 \
  retire-failed-dispatch --id <request-uuid> --version <current-version> \
  --reason "historical dispatch failed before a worker started"

python3 /opt/vapor-platform-server/deploy/scripts/deploy-request-queue.py \
  --database /var/lib/vapor-server/platform/platform.sqlite3 \
  reject-superseded-pending --id <request-uuid> --version <current-version> \
  --reason "superseded by current main"
```
