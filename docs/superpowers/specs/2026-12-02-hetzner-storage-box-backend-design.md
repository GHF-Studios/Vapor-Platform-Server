# Hetzner Storage Box backend for Vapor Artifact and Build Cache

## Intent

Move the growing Artifact release payloads and Build Cache snapshots off the small Strato VPS filesystem onto the separately provisioned 1 TB Hetzner Storage Box, while keeping the existing Vapor HTTPS endpoints and service ownership intact.

## Goals

- Mount the Storage Box privately on the Strato host using SMB/CIFS over the internet.
- Keep Artifact and Build Cache in separate directories on the mounted storage.
- Preserve the current Artifact and Build Cache HTTP APIs, public URLs, signatures, and service binaries.
- Make an absent or failed mount fail closed: services and publication must not write into the empty mountpoint on the VPS root disk.
- Preserve existing data during cutover and ensure export/restore workflows explicitly depend on the remote-backed state.
- Prove basic read/write, atomic publication, service access, and recovery after mount interruption before using the backend for a full Client CI publication.

## Non-goals

- Expose SMB, SSH, or WebDAV to Vapor clients or CI consumers.
- Move unrelated Platform state or source checkouts to the Storage Box.
- Replace Artifact or Build Cache with a new storage service/API.
- Treat the Storage Box as block storage or as a public CDN.
- Enable WebDAV.

## Decisions and constraints

- Leslie selected SMB, SSH, and External Reachability for the Storage Box, with WebDAV disabled. SMB uses the Storage Box account password; an SSH key is optional for SMB and does not block this design.
- The Strato VPS remains the public application host. Its existing HTTPS Artifact and Build Cache routes remain the public face.
- Platform deployment owns host mount configuration and service orchestration. Artifact and Build Cache remain separate services with their own roots.
- Mount root: `/srv/vapor-storage`; service data roots: `/srv/vapor-storage/artifact` and `/srv/vapor-storage/build-cache`.
- Storage Box credentials must be entered privately on the VPS and stored in a root-owned, mode-0600 credentials file. No password, SSH private key, or service secret enters Git, GitHub, or chat.
- The dedicated local SSH key at `<VAPOR_ROOT>/keys/vapor-storage-box` is for optional SFTP/SSH access only. It does not authenticate SMB. CI continues to publish via the existing HTTPS Artifact API and receives no direct Storage Box credential.
- The mount must be required by the two systemd services and by the release publisher. The local mountpoint must not be a viable fallback write target.
- Existing `/var/lib/vapor-server/updates` and `/var/lib/vapor-server/build-cache` contents are copied and verified before service roots switch. Retain the local copies until the remote-backed path is healthy; prune only after a successful recovery/export check.
- Artifact releases and Build Cache snapshots are canonical on the Storage Box; hourly VPS state exports do not duplicate this bulk payload. Full recovery archives record that the same Storage Box must be reattached. A separate copy of the Storage Box itself is outside this host-recovery mechanism.
- Restore tools preserve support for older bundles that contain Artifact release data. Artifact publication, migration, and any restore that mutates Artifact data share one lock.
- SMB credentials use only `/etc/vapor-server/storage-box.credentials`; custom credential paths are rejected so archives cannot silently include a relocated secret. Build Cache temporary/staging files remain on the same filesystem as their final snapshot when atomic rename requires it.

## Approaches considered

1. **Private SMB mount on the VPS (selected).** Keeps Artifact and Build Cache storage behind their existing application APIs, fits the user's enabled protocol choice, and gives both services a normal filesystem root. Risks are network-filesystem latency/availability and CIFS semantics, which must be tested before cutover.
2. **Application-level WebDAV/SFTP client per service.** Avoids a host mount but changes service storage behavior and couples both services to remote protocol details. WebDAV is disabled and neither service currently owns this transport.
3. **Expose the Storage Box protocols directly to consumers.** Avoids proxying bytes through the VPS but leaks backend credentials and bypasses signed Artifact/Build Cache authorization and metadata contracts; rejected.

## Responsibilities

- **Platform deployment:** install/configure CIFS support, mount lifecycle, credentials-file path, mount health guard, and systemd ordering; preserve the data roots in deploy/export/restore operations.
- **Artifact service:** continue owning immutable release layout and channel pointer publication under its configured root.
- **Build Cache service:** continue owning snapshot storage, signing/verification, and availability under its configured root.
- **Vapor clients and CI:** continue using existing HTTPS routes; they do not know the Storage Box exists.

## Outage behavior

If the mounted share becomes unavailable during an operation, CIFS should return I/O errors promptly rather than leave service operations waiting indefinitely. Existing handlers already stage uploads, validate contents, and move/publish their pointers only after validation; failures should remain non-authoritative and be retried by the caller.

## Builder decisions

The implementer may choose exact CIFS mount options, mount unit structure, and test harness details after checking current Hetzner guidance and Linux/systemd behavior. Prefer a root-owned systemd mount unit or equivalent declarative mount configuration. It must not permit silent local fallback, and service restart/boot behavior must remain operable during a Storage Box outage.

## Validation contract

Before production data cutover, verify:

1. The mount is actually CIFS-backed and writable by the `vapor` service account.
2. A missing/unmounted share makes guarded writes and both storage services fail without creating payloads on the VPS root filesystem.
3. Artifact staged publication, checksum verification, and final rename behave correctly on the mounted share.
4. Build Cache snapshot upload/read/verification works through its existing HTTPS service.
5. Hourly state exports exclude Artifact and Build Cache bulk data; full recovery archives declare the Storage Box dependency. Restore behavior preserves the new mount roots and remains compatible with older archives containing Artifact data.
6. Existing routes and service health remain unchanged through the cutover.

Only after these checks may the full Vapor-Client CI publication use the remote-backed Artifact path.
