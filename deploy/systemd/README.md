# systemd

```text
vapor-homepage.service
vapor-docs.service
vapor-identity.service
vapor-diagnostics.service
vapor-deploy@.service
vapor-platform-ops.socket
vapor-platform-ops@.service
vapor-state-export.service
vapor-state-export.timer
vapor-state-only-export.service
vapor-state-only-export.timer
vapor-artifact.service
vapor-build-cache.service
srv-vapor\x2dstorage.mount
```

Each app service is a separate executable and systemd process running as the
`vapor` system user. The Platform process is only the shared admin gateway and
imports only `platform.env`. Service state is owned under `/var/lib/vapor-server`.

The root-owned `srv-vapor\x2dstorage.mount` mounts the Hetzner Storage Box over
encrypted SMB at `/srv/vapor-storage`. Artifact and Build Cache services bind
to that mount and can write only to their own subdirectories. If it disconnects
or fails to mount, those services stop/fail their requests instead of using a
local directory with the same name. The SMB credentials live in the host-only
`/etc/vapor-server/storage-box.credentials` file (root, mode `0600`); the mount
unit references that file and never embeds its contents.

The deploy and state-export units run as root-owned oneshot operations. Each
approved deploy starts its own `vapor-deploy@<request-id>.service`; there is no
periodic deploy timer. The worker checks out and executes one exact
root-approved revision. Workers wait on the shared
`/run/vapor-server-deploy.lock` before claiming their request, so concurrent
approvals serialize instead of being rejected while still marked queued. If a
request expires while waiting, the claim step records it as expired and does
not deploy it. The deploy unit has no start timeout because a first build can
legitimately take a long time. A wedged worker therefore needs operator
attention before later deploy/export/restore work can acquire the shared lock.
Temporary SSH grants use a separate one-shot expiry timer per grant.

The root-owned `vapor-platform-ops.socket` activates one
`vapor-platform-ops@<request-id>.service` per bounded operation request. That
short-lived helper keeps `ProtectSystem=strict`, but can write under `/etc` so
shadow-utils can create and remove its dynamically named account-database lock
and temporary files. This permission does not apply to the long-running
Platform service.

The state-only exporter writes under `/var/backups/vapor-server/state-only`
with its own pointer and retention. It snapshots the SQLite databases online
through SQLite's backup API, so hourly exports do not stop service writers.
The installer disables the legacy full-host timer; its retained archives are
read-only during migration and are never pruned by the new exporter.

Hourly state-only and full recovery exports do not copy Artifact releases or
Build Cache snapshots onto the VPS disk. Full recovery manifests record the
Storage Box dependency, and recovery must reattach the same share before
Artifact or Build Cache is activated. Older archives that contain Artifact
releases remain restorable. The Storage Box itself is the durable copy; this
host-recovery flow does not create an independent backup of that box.
