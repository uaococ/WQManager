# Architecture

This document describes how WQManager is put together, the guarantees it tries
to provide, and where the sharp edges are.

## Goals and non-goals

**Goals**

- Scope file operations to the container and items selected by the user.
- Never touch system data, system groups, daemons, SpringBoard caches or other
  apps' keychain items (WQManager keeps one item of its own: half of its device
  key, in its default access group).
- Make destructive operations recoverable where the platform allows it: staged
  writes, safety backups, journals, hash verification, rollback.
- Degrade gracefully: no crash, no partial UI, no silent "success" when the
  system actually refused a request.
- Stay buildable with public Xcode tooling on a stock, non-jailbroken device.

**Non-goals**

- Jailbreak-style global file access.
- Cross-app data transplantation.
- Bypassing DRM, entitlements or Apple's icon policy.
- Encrypting what other apps write, or anything outside WQManager's own backup
  library. Backups are plain folders.

## Layers

```
┌────────────────────────────────────────────────────────────────┐
│ UI       WQMAppsViewController  WQMCleanerViewController       │
│          WQMBackupsViewController  WQMHistoryViewController    │
│          WQMSettingsViewController  WQMCreditsViewController   │
│          WQMSpaceLensViewController                            │
│          WQMStorageChangesViewController                       │
│          WQMDirectoryChangesViewController                     │
│          WQMFileAuditViewController                            │
│          WQMGlobalFileSearchViewController                     │
│          WQMExportCenterViewController                         │
│          WQMDuplicateGroupViewController                       │
│          WQMFilePreviewViewController  WQMTrashViewController  │
├────────────────────────────────────────────────────────────────┤
│ Services WQMAppScanner  WQMAppIconService  WQMBackupService    │
│          WQMRestoreService  WQMCacheService  WQMScanHistory    │
│          WQMBackupArchiveService  WQMOperationStore            │
│          WQMFileCatalog  WQMFileAudit  WQMTrashStore           │
│          WQMDirectorySnapshot                                  │
│          WQMHousekeeping                                       │
├────────────────────────────────────────────────────────────────┤
│ Access   WQAccess (container query + sandbox extension)        │
│          WQAppsSupport (fs helpers, path safety, hashing)      │
│          WQLaunchServices (display names)                      │
└────────────────────────────────────────────────────────────────┘
```

The app is Objective-C, iOS 26.0 deployment target, with a small share
extension (`WQManagerShare`) that writes imported `.wqbackup` packages into the
App Group inbox and opens the main app.

## Container access

An app's data container is:

```
/private/var/mobile/Containers/Data/Application/<UUID>
```

A normal third-party process cannot open it. WQManager obtains a **sandbox
extension token** for a container using the container-query API:

1. `container_query_create()`
2. `container_query_set_class(query, 7)` — App Group container class
3. `container_query_set_group_identifiers(query, @[bundleID])`
4. `container_query_set_part(query, 3)` — `Library/Caches`
5. try the standard `set_flags` value, then the `worse_query` fallback value
6. `container_query_get_single_result()` → `sandbox_extension_consume()`

The `Library/Caches` part is the trick published by `worse_query`: the issued
extension covers the container root, not just `Caches`. Once consumed, plain
POSIX calls (`open`, `lstat`, `opendir`, `unlinkat`) work.

`WQAccess` caches consumed handles in a bounded LRU (`kMaxGrants`) and releases
them when evicted. A token is considered invalid only when an open fails with
`EPERM`; `EACCES` is treated as a normal permission error and not retried
forever.

### Access capability

Settings shows an automatic conclusion only: device, App Group, signing
evidence, protected data and version, each marked available (green check)
or unavailable (grey). There is no on-demand per-app check.


### Shared containers and extensions

`WQMContainerOverviewService` answers "which containers exist besides the app
I picked". The group list is the union of two things: the group parent directory
(`/private/var/mobile/Containers/Shared/AppGroup`, which a token makes listable
and which returns container names, not paths) and the group paths the
LaunchServices store names. On a device with 244 groups both sources agree, and
the screen shows all of them — the container manager query (class 7) adds
nothing beyond this build's own group on the current runtime.

Sources are recorded separately and shown to the user: the signed entitlement of
this build (`SecTaskCopyValueForEntitlement`), the container-manager query already
used for grants, and the LaunchServices store. A missing source is reported as
missing, never implied.

Identity comes from the container label (`com.apple.containermanager.identifier`)
or from the container-manager identifier for the path; the UUID path is only the
resolution result and is never treated as an owner. `WQMContainerOverview`
deduplicates twice: identical canonical paths (including the `/var` and
`/private/var` aliases) collapse first, then containers that report the same
`st_dev`/`st_ino`. Repeated sightings of one container therefore contribute one
entry and one byte count.

Ownership has three honest states:

- **Verified** — this app's own App Group from its entitlement, or a membership
  the system actually reported (several members becomes **Shared**).
- **Suspected** — only a `group.<bundle id>` name that matches an installed app.
  It is listed in its own section and is never counted as that app's owner.
- **Unknown** — no readable membership source. On a non-jailbroken device other
  apps' entitlements cannot be read and a group container reports only its own
  group id, so this is the default for other apps' groups.

Extensions are matched to a host app by bundle-identifier hierarchy, longest
match first, and only when the host app container is present in the same scan;
otherwise the host stays unknown instead of being guessed.

Sizing reuses `wq_measure_tree_budgeted` with per-container caps (200,000 entries
or 12 seconds) for shared groups and extension containers alike. A capped
measurement is reported as a lower bound, and grants are dropped after each
container so the process stays below the kernel's token limit. A container that
was discovered but never opened is marked "not measured", not "unreadable";
`unreadableCount` and `unknownSizeCount` only cover probed containers.

A build signed without the App Group entitlement cannot enumerate class-7
containers at all — `container_query` answers with nothing while LaunchServices
still lists every extension container. The result therefore carries
`appGroupEntitled`, and the screen names the signing limit instead of presenting
"0 shared containers" as a property of the device.

Browsing, previews, and exports read the source. An export stages copies of
selected items and removes them when sharing finishes. Extension containers
support browsing, previewing, and exporting when readable.

### Cleaning a shared container

The browser offers Move to Recycle Bin for readable App Groups. The
ownership label describes the available evidence. The confirmation explains
that other apps sharing the group lose access to the moved items immediately.
A move can fail even when the container is readable, and a partial move is
reported as a failure with the number of items left in place.

Selection and long-press actions use the same confirmation flow. Moving a
single file requires scope confirmation. Folders and batches also require a
typed confirmation. Successful moves record the source folder in the bin
manifest and appear in History. Individual items can be restored from
Settings › Space Lens Bin if the original destination is accessible and free.

### Storage trends

`WQMStorageTrendView` draws one polyline over the recorded samples. Colour is
per segment and follows direction: growth uses `dangerColor`, shrinkage
`highlightColor`, a flat step stays secondary. The newest size is printed on the
left and the latest comparable delta on the right, so the number the user came
for is not something they have to read off the axis. A break in comparability
starts a new segment, an isolated sample keeps a dot, and histories longer than
72 points are thinned with the newest sample and every break preserved. The
vertical scale keeps 14% breathing room so a nearly flat series is not pinned to
an edge, and consecutive scans seconds apart keep a minimum horizontal gap.

### Identity checks

The per-app cache cleaner re-verifies, immediately before deletion:

- the container's `st_dev` / `st_ino` match the values captured at scan time;
- the canonical path is inside the expected container;
- no symlink in the ancestry redirects outside the container;
- the relative path is in the allow-list (`Library/Caches`, `tmp`).

These checks live in `WQAppsSupport` and `WQMSafetyPolicy`.

## App enumeration

`WQMAppScanner` enumerates containers under
`/private/var/mobile/Containers/Data/Application`, grants each one, derives the
bundle identifier via the container label and the display name via
`WQLaunchServices` (Launch Services store + built-in table), then measures the
tree. Results are cached in the App Group so the list opens instantly; a refresh
runs on demand.

Short ASCII names (five letters or fewer) are not in the Launch Services string
table: the name and display-name fields of the bundle record hold them inline.
The low two bits are `01`, and the 30 bits above are five 6-bit characters, high
first and zero-padded in front (2–27 `a`–`z`, 28–53 `A`–`Z`).
`WQLSInlineString` decodes them; any code it has not seen (a 0 or 1 inside the
name, 54–63) returns nil and the name falls back as before, so nothing is
guessed. When two store layouts match the same number of containers, only names
read from the string table count towards choosing one, so the inline names do
not change which layout wins.

## Backups

On-disk layout:

```
<BackupRoot>/<UUID>/
  manifest.plist
  Documents/...
  Library/...
  tmp/...            (full backups only)
```

`manifest.plist` contains at least:

- `Format`, `Complete`, `BundleID`, `DisplayName`
- `Scope` (`quick` / `full` / custom), `ScopeCode`
- `Parts` (`Documents`, `Library`, `tmp`), `PartHashes` (content signatures)
- `Created`, `SystemVersion`, optional `Reason`

The list distinguishes three states instead of one "verified" word:
`recordAtPath:` passing means the manifest and directory shape are readable
(清单检查通过); `+contentVerifiedAtForPath:` reports the last full content hash
check for that directory; `+anomalousBackups` lists directories that
`recordAtPath:` rejected, so a damaged backup shows up under「异常备份」with its
reason instead of silently disappearing from the list. The verification stamp
lives outside the backup unit (`<BackupRoot>/.verification/<bundle>/<dir>.plist`,
key `VerifiedAt`) because `WQMBackupSelection` treats any unregistered file in
the payload as corruption.

Writing is staged: copy to a temporary directory, hash, then atomically move into
the store. A backup is only visible once `Complete` is true and every part hash
matches.

After a part is copied, `WQMBackupSettleCopy` compares the source and the copy
entry by entry: kind, permissions and link target, plus size and modification
time for files. Inode numbers, change times and folder times are left out —
copying sets them, and system services touch them without changing what a
reader of the backup sees. Entries that differ are read again with
`wq_copy_entry` (staged, then swapped into place) and removed from the copy when
they are gone from the source, for up to three rounds. What still differs after
that is listed in the manifest as `ChangedDuringBackup` (at most 200 paths, with
`ChangedDuringBackupCount`), and the backup completes with the last version read.
Until 0.7.0 a single changed identity field anywhere in the tree failed the whole
backup, which made some apps impossible to back up on device.

Quick backups copy `Library` with `wq_copy_contents_paced_excluding`, leaving
out `Library/Caches`, and record it in `ExcludedPaths`. Restoring such a backup
replaces `Library` as a whole, so the target's caches end up empty.

Restore, interrupted-restore repair, duplicate cleanup and recycle-bin moves
use `wq_app_run_state`: running refuses, not running proceeds, and unknown
proceeds only with the user's confirmation (`WQMAppClosedPrompt`, passed down
as `targetConfirmedClosed` / `appsConfirmedClosed`). A container with no known
owners counts as unknown. Backup refuses an app seen running; cache cleanup
skips it.

`.wqbackup` export is a copy of the backup directory with the manifest intact;
import copies the package into a temporary location, re-validates the manifest
and every part hash, then publishes it into the store. No zip layer is involved,
so exports are transparent folders that can be inspected with normal tools.

### Directory selections, notes and protection (0.4.0)

Quick/full backups continue to use format 2. Format 3 is used only for custom
backups. It stores `RequestedParts` (the exact selected directories) separately
from `Parts` (directories present in the payload). Paths stay inside Documents,
Library or tmp; canonicalization rejects traversal, case aliases and overlapping
selections. Unregistered payload ancestors/siblings and linked ancestors are
rejected. Older versions reject format 3 rather than interpreting it as a full
restore.

Restore and its automatic safety backup use the same requested directories,
including selections missing from the source or target. Journals retain that
exact scope for rollback and manual recovery. Unselected siblings are preserved.
Retention groups custom backups by app and directory selection.

Optional `Note` and `Protected` fields travel in the manifest. Notes are limited
to 300 characters. Metadata writes stage a separate file outside the backup
unit, synchronize it, and rename it into place. Protection is enforced by both
manual deletion and retention; protected copies do not consume the ordinary
retention allowance. Metadata updates and pruning share a lock.

### Read-only indexes and serial batches (0.4.0)

`WQMScanHistory` stores at most 60 completed scan snapshots and caches the loaded
history. Unknown measurements and changed device/inode identity break a series.
The total trend connects adjacent snapshots only when the measured bundle IDs and
their device/inode pairs match. An entirely unmeasured scan leaves a gap rather
than connecting the nearest plotted points.
It adds no background scans or new data access.

`WQMFileCatalog` walks directories through no-follow descriptors with limits of
50,000 files, 100,000 entries and 64 directory levels. Search is in the bounded
metadata index, showing up to 1,000 results. Links and special nodes are skipped;
unreadable or limited scans are explicitly partial. Backup comparison requires
complete indexes, excludes manifests, and distinguishes metadata from optional
streamed SHA-256 content comparison. Exact hashing verifies the file identity
captured at index time and rejects mutations while reading.

### Directory snapshots (0.5.1)

`WQMDirectorySnapshot` turns one `WQMFileCatalog` walk into a metadata-only
record: total bytes, per-folder byte and file counts, and the largest files.
Relative paths, sizes and modification times are stored; file contents are never
read. The in-memory and persisted record keeps up to 8,000 file entries and the
3,000 largest folders (by bytes) and flags both truncations, while folder
aggregates still use every file the catalog returned. Capture opens the
container through the same grant, identity check and long-operation gate as the
other read-only directory tools, then drops the grant.

`WQMDirectorySnapshotStore` writes one binary plist per app under
`Application Support/WQManager/DirectorySnapshots`, keeps the newest six records
per app, and retains at most ten apps by file modification date. A snapshot is
saved only after the catalog walk completes.

The screen opens with a live usage section instead of an empty record prompt:
`wq_measure_children` lists the container's largest folders (up to 8, sorted by
bytes, with `Library` expanded one level so its children can be reached in one
tap) under a 20-second budget, and the section footer says when the measurement
was partial. Recording lives only in the navigation bar, so no action is
duplicated as a row; history appears as its own section once a record exists.

Comparison uses two complete records from the current device/inode. It defaults
to the previous record and lets the user select an older baseline. Total deltas
use the entire scan. With a capped directory index, only folders whose values
are known on both sides contribute to folder deltas. The results show up to 500
changed folders by magnitude and up to 200 added, removed or resized files per
category when both file indexes are complete. The "Folders" action opens the
screen from the app's storage detail. Result rows link into Space Lens.

New directory readers use the long-operation gate so they do not release a
container token during a conflicting mutation. `WQMBackupQueue` is main-thread
owned and invokes the existing service sequentially. Stop marks pending jobs
cancelled and lets the current backup complete; retry selects failed jobs only.
The queue atomically persists identifiers, names, statuses and quick/full scope,
never container paths. On reload, running jobs become interrupted. Explicit
resume resolves current apps, rejects ambiguous identifiers, and rechecks access
through the existing backup service. Completed jobs are skipped; interrupted
jobs restart as a new backup. Persistence failure prevents starting the next job.
Backgrounding suspends subsequent jobs and requests only iOS's bounded grace for
the active one. Returning to the foreground continues an in-process queue;
process restart always needs explicit resume.

### Progressive scans, search and previews (0.4.3)

`WQMAppScanner` uses a serial queue and emits detached model snapshots every 12
apps, at the end of its quick pass, and after each deferred measurement. UI and
worker models do not share mutable measurement state. Cancelling restores the
previous list and prevents index/history persistence. Single-app refresh checks
container identity before measuring, preserves the full-index timestamp, and
does not append a whole-scan history sample. Index writes use a serial worker.

Navigation is not a cancellation signal. Leaving the Apps tab or opening a detail
page keeps a running scan alive, because the scan only reads container metadata;
the summary keeps showing its live status, incoming rows are held back while the
screen is off-window and flushed when it returns, and no second scan is started.
Cancellation stays tied to the banner's Cancel button and to tearing the screen
down, so a scan the user stopped is still the only scan that ends early.

The banner is a lease, not a property of the screen. Leaving the Apps screen
ends the lease, which hides the capsule and frees the app-wide long-operation
gate for a backup or an export started on another tab; coming back takes a new
lease only when the gate is free, and the summary shows the live scan either
way. Ownership lives in a small lease object because a scan can outlive its view
controller: `-end` runs at most once, and a lease that was already ended never
hides a banner another operation has since taken over. Under `WQM_UI_FIXTURES`
the capsule's activity indicator is not animated, because XCUITest waits for
animations and would never manage to tap the tab bar while a scan is running.

File catalogs sort once after indexing; queries stop at their result limit.
The file screen debounces for 180 ms, searches on a serial worker, and rejects
stale results by generation. Text/JSON reads and ImageIO thumbnail decoding run
off the main thread. Text is capped at 64 KiB including expanded JSON; truncated
UTF-8 keeps a complete scalar boundary. Thumbnail dimensions are capped at 4096
pixels. Hex previews read at most 4 KiB; sharing still uses the full source file.

### Structured working copies (0.4.3)

`WQMStructuredFile` owns a private `WQMInspect-UUID` workspace. After the user
closes the source app and confirms copying, no-follow descriptor reads copy the
input (and SQLite WAL if present). Device/inode, size, mtime and ctime are checked
before/after each copy and again across all inputs. Links, changing inputs and
nonempty rollback journals fail. This is a best-effort stable copy, not an atomic
snapshot of a concurrently running app. SQLite receives only workspace paths.
The file header (`SQLite format 3` or `bplist00`) selects the inspector before the
extension, so extensionless databases such as `Envelope Index` and binary plists
without `.plist` still open as structured files. Loading is two-phase: the banner's
cancel action sets `cancelled`, polled at every 64 KiB chunk and each file
boundary; a cancelled or failed load removes its workspace.

Binary/XML plists are limited to 8 MiB; the UI paginates containers at 200 items.
The database and WAL share a 512 MiB budget. SQLite runs with query-only,
defensive and untrusted-schema settings; virtual tables are excluded. Queries
have a 3-second progress deadline, 128 columns, 100 rows and 2 MiB aggregate
display data per page. Values show at most 4 KiB; BLOBs show their byte count.
A past-the-end page returns an empty page, which the UI reports as the last page
instead of showing an impossible row range.

Selected-table CSV uses the same value bounds, neutralizes formula prefixes,
streams up to 10,000 rows / 16 MiB with a 10-second progress deadline, and removes
incomplete exports. A serial worker and generation checks protect navigation.
Sharing retains the workspace until completion; deallocation removes it and
housekeeping removes stale tool-owned workspaces after interrupted processes.

## Backup storage

| Module | Role |
|---|---|
| `WQMBackupRegistry` | Where each backup came from (local, safety, imported, legacy) and its fingerprint; only a registered safety backup may be rolled back to. |
| `WQMBackupStorage`, `WQMStorageMigration` | The library outside `Documents`, the Files and system-backup switches, file protection classes, the move from 0.7.0. |

The library holds backups under `<bundle ID>/<timestamp>`. Backups left in the
old encrypted format under `_encrypted/<BackupID>` are listed as an
unsupported old format so they can be deleted; nothing else can be done with
them, and no code opens them.

## Restore state machine

Restore only targets the same bundle identifier. The high-level sequence:

1. Validate the backup (`Complete`, hashes, target bundle ID installed).
2. Ask the user to close the target app; verify the process is gone.
3. Take an automatic safety backup of the current container.
4. Write a recovery journal entry.
5. Copy parts into place, part by part.
6. Re-hash the container.
7. On failure: roll back from the safety backup and record the rollback.
8. On crash: offer manual recovery from the journal on next launch.

Interrupted or failed operations are recorded in the operation store with
enough context for the recovery UI.

### Restore Center (0.6.2)

`WQMRestoreWorkbenchViewController` sits in front of the state machine as an
inspection step. It is built in one of two shapes:

| Entry | Initializer | What it can show |
|---|---|---|
| Apps → an app → Restore Center | `initWithBackups:targetApp:restore:` | the app's backup timeline, newest first, plus the impact preview |
| Backups → a backup → Restore Center | `initWithBackup:targetApp:restore:` | one backup; impact preview only when a target app is attached |
| After a migration import | `initWithBackup:targetApp:nil restore:nil` | package verification, then the user attaches a target by opening the app |

`+[WQMRestoreService inspectBackup:targetApp:completion:]` runs
`WQMRestoreVerifyBackup` first and then computes one impact per requested part:

- a part present in both the backup and the container is compared by
  `WQAppsSupportTreeContentSignatureCancellable` against the stored part hashes,
  yielding `Unchanged` or `Replace`, and `Add` when the target lacks it;
- a part requested but absent from the backup is `lstat`ed: absent or empty is
  `Empty`, non-empty is `Clear`, because apply purges requested parts before
  copying the ones the backup carries;
- anything unreadable is `Unknown`.

The continue button stays disabled unless the verification passed, every
requested part produced an impact, and no impact is `Unknown`. The typed-name
confirmation stays where it was: the workbench only narrows what the user is
agreeing to, it does not replace `WQMConfirmationGate` or the safety backup.

In the low-load profile steps 4 and 5 compare metadata captured after the first
verification instead of re-reading every byte, and apply/rollback keep their
post-copy hash check.

## Wi-Fi sharing and migration (0.6.2)

Both features move bytes between two devices on the same network; neither uses a
server, an account or a cloud bucket.

### Wi-Fi Share — one file to one browser

`WQMWiFiShareSession` opens an `nw_listener` on a secure-TCP parameter set with
the TLS protocol disabled (`nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, ...)`)
and requires the Wi-Fi interface. It is plain HTTP; the UI says so and asks
the user to use a trusted network.

| Bound | Value |
|---|---|
| Request header | 8 KiB (`WQMShareHeaderLimit`) |
| Chunk size | 64 KiB (`WQMShareChunkSize`) |
| Connections | 3 (`WQMShareConnectionLimit`) |
| Peer idle timeout | 20 s, one-shot timer per connection |
| Session lifetime | 15 minutes, then `WIFI_EXPIRED` |
| Address / port wait | 8 s each |

The URL is `http://<wifi-address>:<port>/<lowercase-uuid>`; the UUID is random
per session and the path must match it exactly. Only `GET` and `HEAD` are
answered — anything else, including any other path, gets a 404 and a closed
connection. The response sets `Content-Type: application/octet-stream`, an
RFC 5987 `filename*=UTF-8''…`, `Content-Length`, `Cache-Control: no-store`,
`X-Content-Type-Options: nosniff` and `Connection: close`. The staged file is
opened with `O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK` and must be a regular
file. Losing the Wi-Fi path, leaving the screen, backgrounding the app or the
15-minute deadline ends the session and deletes the staged copy.

### Wi-Fi Transfer — a whole backup to a second device

The sender copies the backup folder on a worker, packs it into
`NSTemporaryDirectory()/WQMExport-Migration-<UUID>/<name>.wqmtransfer`, then
shows the same QR/link UI. The transfer code is
`wqmanager://receive?url=<http download URL>&sha256=<64 lowercase hex>`: the
transfer is plain HTTP on the local network, and the digest only checks that
what arrived is what was sent. While the screen is captured
(`sceneCaptureState`) the QR code is hidden; after a screenshot the sender
warns. A code from the old sealed transfer (three items, the third a `key=`)
is recognised by `isLegacyCode:` only to ask for an update.

`WQMMigrationCode parse:` is the only gate, and it is strict by design:

- code length ≤ 700, scheme and host exact, empty path, no user, password, port
  or fragment, exactly two query items;
- the digest must be 64 lowercase hex characters;
- the download URL must be plain `http` (not `https`), must carry a host, a port
  in 1024–65535, and a `/<lowercase-uuid>` path of exactly 37 characters;
- the host must be a private/local address: 10/8, 172.16/12, 192.168/16 or
  169.254/16 for IPv4, `fc00::/7` for IPv6. `127.0.0.1` is allowed only in a
  Debug build that also sets `WQM_UI_WIFI_LOOPBACK`, which is how the simulator
  UI tests exercise both ends.

The receiver downloads into `NSTemporaryDirectory()/WQMImport-Migration-<UUID>`
with an ephemeral session: no URLCache, no cookies, no stored credentials,
`allowsCellularAccess = NO`, a 25 s request timeout, a 15-minute resource
timeout and redirects refused outright. The accepted size is
`(freeBytes - WQM_MIN_FREE_SPACE) / 2`, so a transfer can never fill the device.
The response must be `200`, must carry a positive `Content-Length`, and the
received byte count must equal it.

`WQMMigrationArchive` wraps AppleArchive with a deliberately narrow shape: it
writes only `TYP`, `PAT`, `MOD` and `DAT`, accepts only `REG` and `DIR` on the
way in, and rejects a header whose field count is not exactly 4 (file) or 3
(directory). Links, ACLs and extended attributes therefore cannot survive a
round trip. Entry limits are 500,000 entries and `PATH_MAX` paths; path
components must be non-empty, shorter than 128 bytes, free of backslashes and
control characters, and never `.` or `..`; the parent directory must already
have been created by an earlier `DIR` entry. Files are created with
`O_CREAT|O_EXCL|O_NOFOLLOW`, directories are `chmod`ed last in reverse order, and
a failure removes the half-written directory. The sender computes one SHA-256
over the whole package; the receiver checks it before unpacking.

After unpacking, `-[WQMBackupArchiveService importStagedMigrationAtURL:completion:]`
re-verifies the record and `WQMArchiveVerifyPayload`, records an import
operation, publishes the backup under
`<backupRoot>/<bundleIdentifier>/<timestamp>`, re-reads the record as a second
check, and deletes the target on any mismatch. The backup then lands in the
Restore Center preview, where the user still has to choose a target app and
confirm.

### Entry points

- `wqmanager://receive?…` from the system Camera is routed by `SceneDelegate` →
  `WQMMainTabBarController openMigrationCode:` → the receiver, pre-filled.
  Anything `WQMMigrationCode parse:` rejects is dropped silently rather than
  opening the receiver on an attacker-chosen string.
- `wqmanager://import` and `.wqbackup` file URLs keep going to the manual import
  picker and the shared-import path.
- **Read Code from Photo** (`WQMMigrationCardReader`) lets the receiver find the
  same code in a screenshot: a `PHPickerViewController` hands over an
  `NSItemProvider`, the receiver reads the bytes while the temporary URL is
  still alive, and `VNDetectBarcodesRequest` is restricted to
  `VNBarcodeSymbologyQR`. A payload only counts when it starts with
  `wqmanager://receive?` **and** passes `WQMMigrationCode parse:`, so a stray QR
  in the same frame cannot shadow the code. The reader walks at most 12 frames,
  each with its own autorelease pool; images above 24 megapixels are decoded as
  a 2400 px thumbnail (`kCGImageSourceCreateThumbnailWithTransform` also bakes
  in the EXIF rotation), and images under 720 px wide get one 720 px upscale
  pass because a code cropped inside a chat screenshot is often small. The
  receiver refuses provider payloads over 40 MB before decoding and arms a 45 s
  watchdog, so a provider that never calls back cannot leave the row spinning.
  Leaving the page abandons the read (the generation counter is bumped), so a
  late decode cannot present an alert over the screen the user went back to.

## Backup and restore speed

Backup and restore always run at standard speed on a user-initiated queue,
with every verification pass. There is no load-profile setting.


### Scan timing

`WQMPerf` (`WQMPerf.h/.m`) times the scans so that speed work starts from
measurements. `WQM_PERF_BEGIN` / `WQM_PERF_END` time one stretch;
`WQM_PERF_ITEM` / `WQM_PERF_FLUSH` collect one timing per app and write the
total, the summed time and the five slowest apps once. It covers the Apps scan
(container list, names, the quick pass and the deferred pass), every source of
the container list, each Launch Services read and parse, the cleaner scan, Large
Files, Find Files, the action panel, the container overview and every Space Lens
level. Lines go to stderr as `[WQ] perf …` and to `Documents/perf-latest.log`,
which each launch starts afresh.

It is compiled into Debug builds and into builds made with `WQM_PERF=1`; in a
normal Release build every macro is empty and its arguments are not evaluated.
The measurements, the research and the plan they led to are in
[SCAN_INDEX_PLAN.md](SCAN_INDEX_PLAN.md).

## Cache cleaner

`WQMCacheService` scans two targets per app:

| Target | Relative path | Notes |
|---|---|---|
| Cache | `Library/Caches` | may contain offline content |
| Temporary | `tmp` | safe by convention |

Each target can be selected individually. `WQMCleanItem.selectedBytes` is the sum
of selected targets; the cleaner button and the confirmation dialogs use it.
Leaving the Cleaner tab does not stop a scan or a clean; only the banner's Stop
ends a clean early. A Cleaner page opened for one app stops its scan when it is
closed, and a clean it started still runs to the end.
Before deletion the service re-checks container identity, then walks the tree
without following symlinks and deletes regular files and directories bottom-up.

The confirmation flow is two-stage by default: range confirmation, then a typed
confirmation. The second stage can be disabled in Settings
(`WQMCleanDoubleConfirmEnabled`, default on).

## Icons

`WQMAppIconService` tries, in order:

1. `LSApplicationProxy` icon records / sizes / `applicationIconImageForFormat:`
2. private `UIImage _applicationIconImageForBundleIdentifier:format:scale:` —
   only for non-third-party apps
3. `IconServices` (`ISBundleIcon` + `ISImageDescriptor`)
4. `SpringBoardServices` (`SBSCopyIconImagePNGDataForDisplayIdentifier`)
5. the app's `Assets.car` via `CUICatalog`
6. bundle icon files from `Info.plist`
7. parent bundle identifiers, for extensions
8. letter tile

Every candidate goes through two filters: a usability check (≥24 pt, sane aspect
ratio, non-flat luminance) and a placeholder check (fingerprints collected from
known-nonexistent bundle IDs).

On stock iOS, steps 1–4 are refused for third-party apps (`-54`, `-609`), so the
service detects the shared grey placeholder, discards it, and for App Store apps
fetches public artwork from `https://itunes.apple.com/lookup?bundleId=...`.
Results are cached in memory and on disk (`Caches/WQManager/AppIcons`).

On iOS 26, Apple's own apps have layered (Liquid Glass) icons. Their
`iconDataForVariant:` data is a 48-byte header, the bitmap the system has already
rendered, then the layer stack as a BOMStore. `WQMRenderedIconData` decodes that
bitmap (half-float RGBA or 8-bit BGRA, premultiplied) and step 1 takes it first,
preferring the 1024 size and accepting only squares of at least 256 points, so
the 247×320 document-shaped placeholder of sideloaded apps does not replace the
letter tile. Drawing the layers again by hand is no longer used: on iOS 26 it lost
the glyph.

`iconStateForBundleIdentifier:` reports loading, ready or unavailable, and
`WQMAppIconDidResolveNotification` is also posted when the App Store lookup finds
nothing, so the Apps list shows a shimmer while an icon loads, pops the icon in
when it arrives, and shows the letter tile only for apps that have no icon. The
Batch Backup grid requests its icons the same way and refreshes only the tile
whose icon arrived.

## File catalog, search and export (0.5.0)

`WQMFileCatalog` walks one container at a time with a cancellation token and
hard bounds (50,000 files / 100,000 entries / 64 levels). It skips symlinks and
special files, records device/inode/size/mtime/ctime for identity checks, and
can include or exclude `Library/Caches` and `tmp`. A scan is always tied to a
short-lived container grant; the grant is dropped after the catalog is built.

`WQMFileAudit` turns catalogs into `WQMAuditFile` snapshots and provides the
shared pure helpers: large-file ranking, duplicate size buckets, SHA-256
confirmation and the search predicate/sort used by global search. Duplicate
groups are keyed by bundle identifier and content digest, so an identical file
in another app is never presented as a replacement. The cleanup screen requires
at least one unselected copy per app and moves files through `WQMTrashStore`.

Global search scans apps serially on a utility queue and streams each app's
results to the main table. Filtering/sorting runs on the accumulated snapshot
only, with a 300-row display cap; there is no persistent cross-app index.

Export uses a staging tree named `WQMDataExport-<timestamp>`. Every selected
file is checked against its catalog identity before copying, the free-space
guard keeps 256 MiB headroom, and the result is offered through the share sheet
or `UIDocumentPickerViewController`. Operation history is updated only when the
destination completes or the user cancels; `WQMHousekeeping` removes abandoned
staging trees.

## Operation history

`WQMOperationStore` persists an array in `Operations.plist` inside the app
container. Each record has kind, status, app name, bundle ID, byte count,
timestamps, backup path and an optional error message. The history UI groups
records by day and kind; a group of two or more collapses into one card with a
count, total and latest time. A record still marked Running when the store is
loaded from disk is converted to Interrupted with a finish time and an
explanatory message, so a crash or force-quit never leaves a permanent spinner
in history.

`WQMOperationWritesContainer` is the single list of kinds that change what a
container holds (restore, rollback, recovery, clean cache, delete files,
restore from the bin). Adding a new write kind without updating that function
is the way the stale-size bug comes back.

## Cross-screen refresh

`WQMDataRefresh` turns one finished operation record into a plan:
`WQMDataRefreshPlan` names the affected bundle identifiers and the scopes
(`AppData`, `Backups`, `Trash`, `Storage`) that must reload. Only `Success`
records trigger anything; a failed or rolled-back record only invalidates the
backup list. The mapping lives in `+planForRecord:`.

`WQMOperationStore` attaches the finished record to
`WQMOperationStoreDidChangeNotification` under `WQMOperationStoreRecordKey`
(`nil` userInfo means "reload everything").

The Apps tab never rescans on this notification. It coalesces plans for 0.45s,
then calls `-[WQMAppScanner refreshApp:cancellation:completion:]` once per
affected app and replaces only those models, so a cleaned app drops its size
without touching the other rows or the scan history. A refresh requested while
a full scan is running is deferred to the scan's completion instead of
competing with it. Backups, the bin, storage and the focused cleaner each
reload their own scope.

## App overview panel

`WQMAppActionsViewController` puts `WQMAppCompactOverviewView` on the right of
the app header, as a 2×2 grid of small tiles, so the quick actions stay where
they were instead of being pushed down by a full-width card. The tiles are
routes (`WQMAppPanelRoute`), not new features: growth opens the directory
changes screen, backups filters the backups tab by bundle ID, cache pushes the
cleaner already focused on that app, and the fourth tile is the bin when it has
content or the data size (space lens) when it does not.
`WQMAppPanelSummaryLoader` fills the card in two passes: the cheap plist data
first, then a budgeted `wq_measure_tree` walk for `Library/Caches` and `tmp`, so
opening the panel never blocks on a full cache scan.

## Record detail

`WQMHistoryDetailViewController` replaces the old text alert. It renders status,
summary, locations and then a "what you can do next" card whose actions are
derived by the pure function `WQMHistoryDetailActionsForRecord(record,
backupAvailable, safetyBackupAvailable)`. A backup that has since been deleted
reports「备份已删除」instead of offering a dead entry, and a full disk error
surfaces the access-capability entry.

## Next-step prompts

`WQMNextSteps` is the single helper for "the operation succeeded, now what":
one primary action plus at most one secondary, so a success dialog never
becomes a second navigation problem. Backup success offers the restore
workbench with that backup pre-selected; import success opens the workbench;
restore success points at the record and the app; a cache clean returns to the
app it came from; files moved to the bin offer the bin and state that the space
is still occupied until it is emptied.

## Localization and theming

Simplified Chinese only: strings are written inline at the call site
(`WQML(key, fallback)` returns the fallback; there is no strings table). `WQMTheme` centralizes colors,
Radii and typography; the UI uses Dynamic Type everywhere and avoids fixed
heights that clip large text. Shared pieces live there too: `WQMMakeSymbolDisc`
for the round symbol discs and `WQMPillConfiguration` / `WQMPillApplyOutline`
for capsule buttons.

Dates go through `WQMFormatDate` and the `WQMLanguageManager` formatters, sizes
through `WQMFormatBytes`, both in Simplified Chinese rather than the system's
language. The formatters are cached. Colors handed to Core Animation (`layer.borderColor`) are fixed when
read, so the views that set one register for appearance changes and set it again.

## Security and privacy

- All processing is local; there is no backend and no cloud storage.
- The app uses Apple's public iTunes Lookup for some icons and contacts GitHub
  when the user taps Check for Updates.
- Backups and logs live inside the app container (and optionally the App Group
  inbox), protected by iOS file protection.
- The app does not read other apps' bundles; it only touches data containers for
  which it holds a sandbox extension.
- The share extension validates package structure and hashes before handing a
  package to the main app.
- Every destructive operation goes through two confirmations in order:
  `WQMTwoStepConfirmation` (deleting a backup, clearing the history, repairing an
  interrupted restore, Space Lens deletion, moving shared-container items to the
  recycle bin, restore). It holds a `WQMConfirmationGate`, so the operation runs
  only after the scope alert and the final alert were both passed; a final alert
  that asks for a typed word runs nothing when the word does not match.
- Shared-container writes need a readable container and a verified write, not
  ownership: the confirmation states which other apps may lose access, and the
  move goes to the recycle bin so it stays restorable.
- The two network features are inbound-facing and deliberately small: one
  listener on the Wi-Fi interface with a random per-session path, a 15-minute
  lifetime, a `GET`/`HEAD`-only protocol, and a 3-connection cap; a receiver that
  accepts only http URLs on private address space, refuses redirects, caps the
  download at half the free space and verifies one SHA-256 before unpacking.
  Both are plain HTTP on the local network, which the UI states; the migration
  code carries only the download URL and the package digest (exactly two
  parameters).
- `NSAllowsLocalNetworking` is the only ATS relaxation, so it covers local
  addresses only; arbitrary cleartext to the public internet stays blocked.

## Known sharp edges

- `-54` / `-609` are expected on stock devices; code must treat "no icon" as a
  normal state.
- Sandbox tokens can become invalid after app updates or reboots; the access
  layer treats `EPERM` as a hint to re-query once.
- Backup hashing walks every file; very large containers take time and the UI
  must stay cancellable.
- Files can change between scan and delete; identity and hash checks are
  best-effort, not a transaction.
- A migration receiver on an IPv6-only Wi-Fi network only accepts `fc00::/7`
  hosts, so a device that hands out global unicast IPv6 addresses reports
  `MIGRATION_NETWORK_SCOPE` ("this network address is not suitable for a
  transfer"). Recovering there needs a manual `.wqbackup` export instead.
