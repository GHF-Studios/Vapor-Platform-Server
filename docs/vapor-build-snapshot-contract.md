# Vapor Build Snapshot Contract

Status: target contract for one signed Cargo target-snapshot path consumed by
both developer setup and ephemeral CI. Candidate orchestration, Client restore,
and portability proof are not implemented or ready until the clean-environment
exercise below has passed.

## Authority and topology

- The primary Vapor VPS remains the sole public and policy authority. An
  optional second VPS may run isolated Linux and Windows target jobs and may
  replicate verified recovery archives. It does not host public routes or own
  service state.
- The second VPS is optional. If it is absent or unreachable, the supported
  local build path remains available, though slower. Worker outage may leave
  the public rolling snapshot stale; it must not block source builds, service
  deployment, or recovery of the primary.
- VM image identity, guest build-environment identity, and the canonical build
  recipe are pinned inputs governed by the one Vapor toolchain lock.
- The worker contract consumes the canonical lock from Vapor Client; this
  Platform repository must not invent a second lock. The recovery bundle still
  records observed host compiler versions for rebuild reproduction, which is
  not equivalent to the canonical product lock. Worker implementation stays
  blocked until the lock artifact and identity are available to the operation.
- Worker capacity, environment pinning, access, and Windows toolchain licensing
  must be proven before publishing snapshots. Until then, candidates can be
  built through the explicit local path; unvalidated output cannot replace the
  current snapshot.
- The Build Cache service owns current snapshot manifests and archives. Platform
  Server owns orchestration and route composition, not cache policy or files.
- Platform orchestration is the only publisher. A worker or local build can
  submit only the candidate named by its target-scoped build operation; it
  cannot select or replace a current snapshot directly.

## Separate build paths and implementation status

The target architecture shares canonical source and toolchain inputs and uses
one optional signed target snapshot through Vapor; orchestration and
correctness boundaries remain separate. Current behavior is distinguished
from that target below:

| Workflow | Owner | Current behavior |
| --- | --- | --- |
| Developer's ordinary source build | Vapor Client | Vapor runs managed Cargo in canonical per-workspace target roots. No snapshot restore caller is connected yet. When enabled, the shared snapshot is an optional seed; absence or failure must not block local builds. Client restore and the canonical build recipe are Client-owned and are not verified by this Platform checkout. |
| Ephemeral CI build | Vapor Client workflow + Vapor Client | The current release workflow invokes Vapor for managed builds, but has no snapshot restore caller. When enabled, CI will call the same Vapor restore/build path as Developer setup, then perform the requested build with the pinned toolchain; a miss or failure falls back to a cold Vapor-managed build. There is no CI-exclusive compiler-result cache. |
| Approved Platform service deployment | Platform Server | The approved deploy worker builds the selected service from its pinned source checkout on the primary host using local `cargo build --release --locked`; this does not call Build Cache and does not require the optional worker. |
| Official target-snapshot publication | Platform orchestration + Build Cache | Build Cache validates and promotes candidates, but Platform does not yet implement candidate-build orchestration or worker lifecycle. A current cache entry is not evidence that a worker produced it. |

The local build fallback is therefore a correctness and availability path for
source workflows, not an automatic snapshot publisher. Candidate execution is
only an accelerator for a future snapshot-candidate workflow; it must not become
a prerequisite for approved service deployments, local source builds, CI builds,
or primary-host recovery. Until snapshot orchestration is implemented and
exercised, do not describe target snapshots as automatically rebuilt or
available for either target.

## Supported target identities

The first supported targets, taken from the current Vapor app-source manifest,
are:

| Platform slug | Rust target | Guest |
| --- | --- | --- |
| `linux-x86_64` | `x86_64-unknown-linux-gnu` | Pinned Linux VM |
| `windows-x86_64` | `x86_64-pc-windows-gnullvm` | Pinned Windows VM |

The platform slug is presentation metadata. The Rust target triple is the
authoritative cache namespace. A target or guest-image change requires a new
Vapor/toolchain lock state; clients do not choose historical generations.

## Current snapshot API

Public reads are served beneath `/api/build-cache/`:

```text
GET /v1/targets/{target-triple}/current/manifest.json
GET /v1/targets/{target-triple}/current/manifest.json.sig
GET /v1/targets/{target-triple}/current/snapshot.tar.zst
```

Every request supplies the exact current client and lock identities:

```text
X-Vapor-Client-Version: <current rolling version>
X-Vapor-Lock-SHA256: <lowercase SHA-256 of canonical Vapor.lock bytes>
X-Vapor-Toolchain-Lock-SHA256: <lowercase SHA-256 of canonical toolchain-lock bytes>
```

The atomic `targets/{target}/current` pointer stores a schema version, the
current manifest digest, the operation ID that promoted it, and the promotion
Unix timestamp. This is the latest successful promotion record, not an
append-only audit log or a report of failed VM jobs.

The service returns `404` when that target has no current snapshot, `426 Upgrade
Required` when client or lock identity is stale, and `404` for unsupported
targets. Responses never reveal host paths, VM addresses, or secrets. The
current manifest is `no-store`; the archive may use immutable caching only when
addressed by its verified content digest. The manifest response includes a
strong ETag equal to its quoted manifest digest. The client sends that value as
`If-Match` on the signature and archive reads. The service returns `428` when
those generation-pinned headers are absent and `412` if the requested
generation is no longer current. A per-target read/write lock coordinates
generation checks and archive opening/streaming with pointer promotion and
cleanup, so promotion cannot remove a generation while it is being streamed.
The client restarts the full manifest/signature/archive sequence on `412` (or
when the signed archive size/digest disagrees), with a bounded retry before
falling back to the Vapor-managed cold build.

Builder submission is internal and not exposed through the public route:

```text
POST /v1/internal/targets/{target-triple}/candidate
```

It requires a short-lived builder credential issued by VPS orchestration,
bound to the target, current lock identities, and one operation ID. The service
validates the candidate before atomically switching the `current` pointer. This
pointer records the manifest digest, operation ID, and promotion time in one
atomic file, providing the latest successful-promotion record with the current
snapshot identity. The previous current snapshot remains available until
validation and promotion have both succeeded.

## Signed manifest

`BuildSnapshotManifest` schema version 2 is UTF-8 JSON with these required
fields:

```text
schema_version                 integer, exactly 2
key_id                         trusted Build Cache signing-key identifier
vapor_version                  exact rolling Vapor producer release (signed provenance)
vapor_lock_sha256               lowercase SHA-256 of canonical Vapor.lock bytes
toolchain_lock_sha256           lowercase SHA-256 of canonical toolchain-lock bytes
build_host_triple               Rust host triple for build scripts, proc macros, and host tools
target_triple                   one of the exact supported Rust target triples
build_recipe_sha256              SHA-256 of the canonical resolved recipe descriptor
builder_environment_digest      SHA-256 of a stable descriptor for artifact-relevant builder inputs
source_manifest_sha256          signed provenance digest of the immutable source and submodule pins
archive_sha256                  lowercase SHA-256 of the complete snapshot archive
archive_size                    exact archive size in bytes
created_at_utc                  RFC 3339 UTC timestamp
```

The detached signature is lowercase hexadecimal Ed25519 over the exact
`manifest.json` response bytes. The Build Cache signing key is dedicated to
snapshots and separate from the Vapor application-release signing key. The
Build Cache service stores only the public key and key ID, then pins them into
the operation ticket. The matching private key belongs only to an isolated,
protected snapshot-signing job; neither Platform orchestration nor the
candidate-building job receives it. Vapor receives the public trust pin through
authenticated Vapor release metadata. Key rotation must overlap trusted public
keys across a client update. This signing job and public-key deployment are not
implemented yet; cache publication remains unavailable until trust is wired
end to end. VMs receive only short-lived candidate-upload credentials.

The compatibility identity is both lock digests, build-host triple, target
triple, recipe digest, and stable builder-environment digest. The signed
`vapor_version` records the producer release but does not invalidate a
compatible snapshot when the client release rolls forward. Client API requests
still require the exact currently supported release, and candidate operation
tickets pin the producer's exact release. The identity excludes source revision/provenance, physical runner identity,
username, home path, checkout path, and CI job ID. The source-manifest digest
is signed and pinned into the candidate operation for auditability, but it does
not select the current snapshot: Cargo checks the consuming checkout and
rebuilds units whose fingerprints no longer match. Each target's configured
build host and environment are supplied respectively through
`VAPOR_BUILD_CACHE_LINUX_BUILD_HOST_TRIPLE` /
`VAPOR_BUILD_CACHE_WINDOWS_BUILD_HOST_TRIPLE` and the corresponding
`*_ENVIRONMENT_DIGEST` variables.

The recipe owner derives `build_recipe_sha256` from canonical, fully resolved
recipe bytes covering profile, features, target flags, environment policy,
managed commands, and output layout. A friendly display label is not an
identity. Build Cache validates digest shape and equality with configured and
operation-pinned values; it does not resolve or attest recipe contents. The
configured builder-environment digest has the same trust boundary and must be
generated from a canonical descriptor of the supported host ABI and
artifact-relevant provisioned tools.

Each target has one declared supported build-host OS/ABI baseline. Physical
machines may differ in runner identity, CPU model, username, home, and checkout
path while sharing the current snapshot only when they satisfy that declared
host/target/environment contract. A different host OS/ABI is a cold-build case;
it does not create an implicit second current pointer for that target. Add
another supported host baseline only after the portability experiment proves a
useful and correct restore for it and the storage/build cost is justified.
For the initial baseline, prefer the target's native OS/ABI (Linux for the
Linux target and Windows for the Windows target) so local developers and CI on
that platform can share the same snapshot. The current stable-release workflow
cross-builds both targets on Windows; its Linux artifacts therefore do not
establish the Linux-native build-host baseline and remain a cold-build path
until CI runs the Linux target on a compatible Linux host.

Cargo snapshot roots keep the pinned Rust compiler-host triple distinct from
the runtime target triple. On Windows GNU/LLVM builds, host build scripts and
proc macros use the MSVC Rust compiler host while application outputs target
`x86_64-pc-windows-gnullvm`; both values are part of the Vapor-owned root and
lock identity.

A Cargo target root can contain host-side build-script and proc-macro outputs
during cross-compilation, so matching host/target triples do not prove
portability. Test those entries across distinct compatible builder instances
and ensure Cargo safely reuses or invalidates them before publishing a
production snapshot. Schema 1 is not accepted; no v1 snapshots are configured
or published, so an incomplete identity is never treated as compatible.

## Archive and restore rules

- The `.tar.zst` payload contains one top-level schema-2 `snapshot.json` index
  followed by Cargo output roots. Schema 2 provides the complete inventory
  required for safe bounded extraction. The exact index fields are
  `schema_version`, `build_host_triple`, `target_triple`, `roots`, `entries`,
  `total_file_bytes`, and `total_entry_count`. `roots` is a sorted,
  non-empty list of `core` and/or `projects/<64-lowercase-hex-id>`. This is a
  storage-format allowance, not authority to choose the Client recipe roots:
  the initial shared Developer/CI recipe contains exactly its seven registered
  `projects/<stable-project-id>/` roots and excludes `core/`. Core crate outputs
  are covered through those registered workspaces. Add the separate `core/`
  root only when a real declared consumer and reproducible input contract
  require it. `entries`
  is the complete canonical inventory of every payload file and
  directory, excluding the index member and PAX metadata headers. Each entry
  has exactly `path`, `kind`, `size`, and `mode`: a normalized relative path,
  `file` or `directory`, exact file byte length (zero for directories), and
  portable mode. The index also declares total regular-file bytes and total payload
  entry count. The inventory is sorted and duplicate-free. Its bytes are
  covered by the signed archive digest; it does not define compatibility. Vapor compares
  the host and target to the signed manifest, compares roots to the complete
  canonical recipe inventory, and requires every streamed tar entry and byte
  count to match the index exactly. Do not publish or restore schema 1.
- The zstd stream is exactly one ordinary frame: no dictionary, skippable or
  concatenated frames, or trailing bytes. A declared frame content size, when
  present, must equal the observed decompressed tar byte count. The client
  applies a decoder-window limit and streams output; it never trusts a signed
  declared size as permission to exceed its own limits.
- The tar dialect is deterministic POSIX PAX with only regular files,
  directories, and one per-entry `x` header when `path` or `size` cannot be
  represented in the following USTAR member header. Reject global PAX
  headers, other PAX keys, GNU long-name/sparse extensions, links, special
  files, and unsupported type flags. Apply the PAX header only to the
  immediately following member and validate its effective path, size, and
  mode against the inventory before writing it. Archive members follow the
  inventory order; directories precede their children. After the tar end
  marker, permit only zero padding through the end of the zstd frame.
- The inventory provides non-arbitrary per-entry and aggregate accounting,
  but it does not itself prevent a trusted-yet-buggy producer from exhausting
  disk or decoder memory. Before enabling publication/restoration for a
  target, measure a complete target-filtered candidate and define explicit
  target ceilings for expanded bytes, entry count, index bytes, path lengths,
  and zstd window memory, plus a minimum supported free-space requirement.
  Derive these from the measured candidate, supported clean-install disk
  baseline, and deliberate growth headroom; enforce the same limits in local
  Vapor and CI. Restore must also verify staging-volume free space for the
  staged replacement while retaining the currently active tree. Until those
  values are established, that target is not eligible for publication or
  restore; do not guess a compression ratio or silently derive a larger quota
  from candidate metadata.
- The archive contains one Vapor Cargo-build parent bundle for exactly one
  declared host/target pair. `snapshot.json` is its only metadata member; it
  contains no source repositories, game files, credentials, Cargo
  registry/source cache, or unrelated targets.
- The Client working tree places registered-workspace Cargo outputs beneath
  `<User Data>/cache/build/<build-host-triple>/<target-triple>`, with one
  isolated root per workspace under `projects/<stable-project-id>/`. The
  initial shared Developer/CI recipe contains exactly the seven registered
  workspace roots; Core crate outputs are covered through those projects. The
  separate `core/` root serves generated-composition/native Core operations and
  is outside this recipe. Separate workspaces must not write same-named
  binaries into one Cargo output namespace. Stable workspace IDs are derived
  collision-safely from explicit workspace identity and validated manifest
  location relative to that workspace; display names and absolute checkout
  paths are not filesystem authority. Root builds pass the runtime target
  explicitly and materialize declared binaries/libraries into target-qualified
  staging paths. Local capture and Linux journaled activation now have
  fixture-backed implementations; Windows activation, production candidate
  generation, remote restore, and portable snapshot use remain unproven. The
  complete recipe parent is the snapshot staging/activation unit; restore must
  compare archive roots to the exact recipe, not the generic schema's broader
  path allowance. The existing lock/recovery rules serialize same-workspace
  operations and require whole-host exclusion during activation.
- The target bundle does not contain `<User Data>/tools/cargo/home` or its
  registry index, downloads, and extracted package sources. A clean CI runner
  must make locked dependencies available through Vapor's managed Cargo path
  before Cargo can use restored build outputs. Measure that download separately
  from target restore and compilation. Add a distinct managed dependency
  bootstrap only if measurements show that source acquisition removes the
  target-snapshot benefit; do not bundle the entire Cargo home by assumption.
- The current Build Cache maximum archive size is 16 GiB. Measure the
  target-filtered, compressed candidate size before selecting a full
  Developer-plus-release profile inventory; the existing local output tree is
  not a valid candidate-size estimate because it contains multiple targets,
  projects, and historical build products.
- Archive paths are relative, normalized, unique, and remain beneath the target
  root. Absolute paths, `..`, links, special files, duplicate paths, and
  unsupported entry types are rejected before extraction. The only top-level
  logical payload file is `snapshot.json`; each other logical payload member
  must be a file or directory below a root declared by the signed index and
  then match the complete canonical recipe inventory (seven registered Client
  project roots for the initial shared Developer/CI recipe). A permitted
  per-entry PAX `x` record
  may appear immediately before its member but is control metadata, not a
  payload entry. Windows clients also reject case-only path collisions and
  non-portable path components.
- The client verifies version/lock/host/target/recipe/environment identity,
  Ed25519 signature, archive byte count, and SHA-256 before streaming the
  bounded frame/tar stream into a temporary sibling directory while checking
  every member against the schema-2 inventory and target resource ceilings.
  It performs rollback-safe replacement only
  after extraction succeeds and while holding Vapor's exclusive host lock.
  Directory replacement uses multiple renames on supported platforms, not one
  cross-platform atomic operation; a durable activation journal and startup
  recovery must resolve interrupted transitions before Cargo can use the
  target root. Failure leaves the prior valid root available.
- The manifest, signature, and archive routes resolve the current pointer
  independently. The manifest returns its generation ETag; signature and
  archive requests must pin it with `If-Match`. A stale generation returns
  `412`, and a per-target read/write lock keeps promotion and cleanup from
  changing the archive while it streams. The client restarts the complete
  bounded read sequence when the generation changes or signed archive size or
  digest checks fail. The service stores opaque archive bytes and does not
  prove their zstd/tar structure; the client checks the frame, bounded
  decompressed stream, index, paths, and entry types before activating
  anything.
- A missing or stale snapshot is shown explicitly. Developer workflows may use
  the supported local build path when no current snapshot is available; Player
  workflows that do not compile do not pretend local compilation is available.
  Snapshot absence is never silently reported as a cache hit.
- Promotion is atomic per target. At most one current snapshot per target is
  publicly addressable; old generations are not a client-selectable cache.
- Restore portability is not assumed from matching triples alone. Restore the
  snapshot into a different clean home and checkout path on a distinct
  compatible machine, then record Cargo's actual reuse and invalidation before
  claiming a useful speedup.

## Separation from other services

- Artifact Server remains the signed Vapor application release service.
- Registry remains the authority for canonical product and source policy.
- Content Upload remains separate from both application releases and build
  snapshots.
- Build Cache stores compiler output only; it never stores Mad Max or Loo Cast
  game/depot bytes.
- Whole-system export/import composes the Build Cache service's own export
  format. The cache service decides its retention and consistency rules.

## Shared developer and CI consumption

- Developer setup and ephemeral CI consume the same current signed snapshot
  and the same Vapor restore/compatibility code. They do not maintain separate
  cache protocols or identities.
- CI restore is an optional seed. It runs the checked-out source revision using
  Vapor's pinned toolchain after restore; when no compatible snapshot can be
  fetched, CI performs the normal cold build.
- The server's continued availability is not a runtime dependency for an
  already restored developer workspace. CI has no persistent local workspace,
  so it may need to fetch the snapshot for each job and must always retain its
  cold-build fallback.
- Cargo registry/index/source availability is a separate managed Cargo-home
  concern; the first experiment measures a clean-home dependency fetch plus
  target restore, then an already-populated managed Cargo home to separate the
  costs. Offline-after-restore is tested after dependencies have been fetched.
- Measure download, verification, extraction, post-restore Cargo work, reused
  units, and total setup/build time separately. Compare cold build and restored
  build on the same supported environment before adding host restrictions.
- Do not introduce an sccache/WebDAV compiler-result lane as a second cache
  mechanism. Reconsider it only if the portability experiment shows a concrete
  Cargo target-snapshot reuse failure that it can solve and the owner approves
  that separate scope.
- The initial portability matrix crosses physical machines and user/workspace
  paths within each target's one declared host OS/ABI baseline. Other host
  OS/ABI combinations remain cold-build cases unless evidence supports adding a
  baseline explicitly.

Cranelift and mold remain candidate measurements, not defaults. Production
artifacts continue using the canonical locked Rust/LLVM build recipe unless a
separate target contract proves another backend produces acceptable outputs.
