<h1 align="center">WQManager</h1>

<p align="center">
  <img src="docs/images/icon.png" width="120" alt="WQManager icon">
</p>

<p align="center">
  <strong>An open-source iOS app data manager, backup tool and per-app cache
  cleaner for iOS 26 and later — no jailbreak required.</strong>
</p>

<p align="center">
  <a href="https://github.com/hseons/WQManager">github.com/hseons/WQManager</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/hseons/WQManager"><img src="docs/images/star.svg" width="16" alt="star"> Give it a star if it helps～</a>
</p>

<p align="center">
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="SAFETY.md">Safety</a> ·
  <a href="docs/ARCHITECTURE.md">Architecture</a> ·
  <a href="docs/BUILDING.md">Building</a> ·
  <a href="docs/FAQ.md">FAQ</a>
</p>

> WQManager is not affiliated with Apple. iOS app data is private by design;
> this project only works because of a sandbox-extension technique published in
> [worse_query](https://github.com/forcequitOS/worse_query). Read
> [SAFETY.md](SAFETY.md) and [DISCLAIMER.md](DISCLAIMER.md) before using it on a
> device that holds data you care about.

> Found a problem or have an idea? Please
> [open an issue](https://github.com/hseons/WQManager/issues) — feedback is
> welcome and helps make the app safer for everyone.

## What it does

WQManager is built around three workflows:

1. **Back up** an app's data container (`Documents`, `Library`, optionally `tmp`)
   as a verifiable `.wqbackup` package.
2. **Restore** that package back into the same app, with an automatic safety
   backup, a recovery journal, post-write hash verification and rollback.
3. **Clean** the selected app's `Library/Caches` and `tmp` directories from the
   Cleaner tab, with per-directory selection and a hold-to-confirm sheet.

Everything is local. No account, no analytics, no cloud.

## Screenshots

The 0.7.1 interface on the iPhone simulator with sample data. The images follow
your GitHub theme: light or dark.

<table>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/home-dark.png"><img src="docs/images/screenshots/home-light.png" width="240" alt="Applications"></picture><br><sub>Applications</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/tools-dark.png"><img src="docs/images/screenshots/tools-light.png" width="240" alt="Tools"></picture><br><sub>Tools</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/space-changes-dark.png"><img src="docs/images/screenshots/space-changes-light.png" width="240" alt="Space changes"></picture><br><sub>Space changes</sub></td>
</tr>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/space-changes-detail-dark.png"><img src="docs/images/screenshots/space-changes-detail-light.png" width="240" alt="Space change detail"></picture><br><sub>Space change detail</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/large-files-dark.png"><img src="docs/images/screenshots/large-files-light.png" width="240" alt="Large files"></picture><br><sub>Large files</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/file-search-dark.png"><img src="docs/images/screenshots/file-search-light.png" width="240" alt="File search"></picture><br><sub>File search</sub></td>
</tr>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/file-search-results-dark.png"><img src="docs/images/screenshots/file-search-results-light.png" width="240" alt="Search results"></picture><br><sub>Search results</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/batch-backup-dark.png"><img src="docs/images/screenshots/batch-backup-light.png" width="240" alt="Batch backup"></picture><br><sub>Batch backup</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/shared-data-dark.png"><img src="docs/images/screenshots/shared-data-light.png" width="240" alt="Shared data"></picture><br><sub>Shared data</sub></td>
</tr>
</table>

## Features

### App overview

- Enumerates installed app data containers through an App Group container
  query, without reading the app bundles.
- Shows each app's data size, container identity status and limited-access
  warnings.
- Reads display names from the Launch Services store, with a built-in fallback
  table for common system apps.
- Resolves app icons from local sources when the system allows it, detects the
  generic grey placeholder that iOS returns for denied requests, and falls back
  to App Store artwork (iTunes Lookup) for store apps. See
  [Icons on stock iOS](#icons-on-stock-ios).
- Filter by size and source, sort by scan order / name / size, and search by
  name, Bundle ID or pinyin initials. Filters and sort are remembered.

### Backup

- Quick backup: `Documents` + `Library`, without `Library/Caches` (as Apple's
  own backups leave it out).
- Full backup: `Documents` + `Library` (including `Library/Caches`) + `tmp`.
- Checked entry by entry after copying: each file is compared with its source by
  size, modification time, permissions and type. A file that changed meanwhile
  is read again, up to three times; one that keeps changing is listed in the
  manifest and the backup still completes with its last version.
- Staged publication: data is copied to a temporary directory, verified, and
  only then moved into the backup store.
- Every part is content-hashed; the manifest records the app name, bundle ID,
  scope, iOS version, timestamps and per-part hashes.
- Backups can be exported as a `.wqbackup` package and imported again through
  the share sheet or Files.
- The list is grouped per app with per-group totals and a search field;
  optional retention (keep all / 1 / 3 / 5 / 10) trims old backups and never
  touches automatic safety backups.
- Load profiles: Standard, Automatic (backs off when the device gets hot) or
  Low-load, chosen in Settings. SHA-256, safety backups and rollback are kept
  in every profile.

### Backup storage

- Settings › Backup Storage: whether backups show in the Files app and go into
  iCloud or computer backups (both off by default).
- Backups are plain folders: anyone with the files can read them.
- Backups made in the old encrypted format are shown as an unsupported old
  format. They cannot be restored, browsed, checked, exported or transferred;
  they can only be deleted.

### Restore

- Open Restore Center from Apps, or from a backup in Backups. Select a version to
  verify its content hashes and see which folders will be added, replaced, or
  cleared. From Backups, the app's current container is looked up by Bundle ID
  first; without one the timeline stays read-only and says why.
- Restores always target the same app (same Bundle ID).
- Target app must be installed, closed, accessible and identity-verified. An app
  seen running is refused; when iOS will not say whether it runs, you are asked
  to confirm it is closed before anything is written.
- Automatic safety backup before writing.
- Recovery journal, post-write hash verification, immediate rollback on
  failure, and a manual crash-recovery path.

### Wi-Fi sharing

- Open Backups → Find Files, choose a file version, then tap Wi-Fi Share. On a
  device connected to the same Wi-Fi, scan the QR code or open the download link.
- The link serves a temporary copy of the selected file. It expires after 15
  minutes or when you leave the screen or app. Use a trusted network because the
  HTTP connection is unencrypted.

- For a whole backup, choose Wi-Fi Transfer from the backup's action menu.
  On the receiving device, open Backups → Import Backup → Receive Backup and
  scan, read from a photo, or paste the transfer code in WQManager.
- A Wi-Fi transfer is plain HTTP on the local network: use a trusted network,
  and let only the receiving phone scan the code. The QR code is hidden while
  the screen is recorded or shared.
- The receiver checks the transfer SHA-256, then verifies the backup manifest
  and contents before opening Restore Preview. Restoring still requires user
  confirmation. Transfers support regular files and folders.
- When the camera is unavailable, pick a screenshot or photo of the code with
  **Read Code from Photo**. Only QR codes are read; plain text and links in an
  image are not.

### Cache cleaner

- Cleans only `Library/Caches` and `tmp` inside the selected app's data
  container.
- Per-app, per-directory (cache / temporary) selection; a ring and a floating
  bar show the selected total, with the clean button beside it.
- Container identity re-checked immediately before deletion.
- A confirmation sheet lists the apps, the amount and the risks; cleaning starts
  only after holding the button for 1 second (Settings can make it a tap).
- Live cancellation and operation history.

### Space Lens

- Browse an app container one level at a time as a bubble map: each child's
  area follows its size, so the biggest folders stand out at a glance.
- Drill into folders, jump anywhere from the breadcrumb, preview files, and
  switch to a precise list at any time.
- Preview images, JSON, text, video and audio in place; other binary formats fall
  back to a bounded hex dump. Text shows up to 64 KiB; full files can be shared.
- Select several items to export or delete, swipe a row to delete one, or
  long-press a bubble for preview, share, copy path or delete.
- Deletions land in a bin (Settings → Data) that can restore items to their
  original folder, remove them, or empty everything.

### File tools

- Large-file and duplicate audit across accessible apps, with type filters,
  SHA-256 verification and per-app duplicate groups. Duplicate cleanup keeps at
  least one copy per app and moves files to the Space Lens bin instead of
  deleting them outright.
- Export center: select files from any app, filter by type, then share the
  staged folder or save it through the system document picker. An export is
  only marked complete after the destination finishes; cancelling removes the
  staging tree.
- Global file search: search user files across every accessible app by file
  name, relative path or app name while results stream in. Filter by type and
  minimum size, sort by path/size/newest, preview in place or jump to the
  containing folder.
- File tools share a bounded catalog (50,000 files / 100,000 entries per app)
  and exclude `Library/Caches` and `tmp` unless a screen explicitly includes
  them.

### Space changes

- Rank apps by growth over the previous scan or the last 7/30 days, with a
  total occupied/net change footer and an all-app trend chart.
- Per-app detail shows current size, change since the previous scan and change
  over the last 7 days, plus the retained snapshot history.
- History keeps at most 60 snapshots; a changed container or a missing
  measurement starts a new series. Growth is not reclaimable space.
- The detail screen's "Folders" action records a metadata-only directory
  snapshot (relative paths, sizes and modification times). Each app keeps six
  records. Choose an older snapshot from the current container as the baseline,
  compare folder and file changes, and open matching folders in Space Lens.
  A complete scan preserves exact totals even when a stored index is capped.

### History

- Every backup, export, import, restore, rollback, cleanup and failure is
  recorded locally.
- Export the whole record set as CSV for a spreadsheet or a bug report.
- Records are grouped by day and operation type; groups collapse into a single
  card and expand to per-item details.

### Interface

- Simplified Chinese interface.
- Light, high-contrast, large-type-friendly layout with Dynamic Type support.
- Legal gate built in.

## New in 0.7.1

Faster. Safer. Smoother.

0.7.1 adds backup encryption, makes scanning much faster, and regroups Settings.

**Backup encryption**

- Backups are encrypted by default and open only on this iPhone; choosing not to encrypt takes a few extra confirmations.
- One more layer of protection: optional **Verify Before Opening Encrypted Backups** with Face ID, Touch ID or the passcode.
- Encrypted backups can be browsed, previewed, compared and verified, and single files recovered.
- Older unencrypted backups can be encrypted.
- Batch Backup asks once whether to encrypt.

**Recovery Password**

- Recovers encrypted backups after the key is lost (reinstall with another signature, cleared keychain, new iPhone).
- Offered after the first encrypted backup; change or remove it in Settings › Backup Encryption.

**Export and Wi‑Fi Migration**

- Exports can carry a password, entered on import; a wrong password imports nothing.
- Wi‑Fi Migration is encrypted all the way; the key is in the QR code and only the phone that scans it can open the transfer.
- The QR code is hidden during screen recording or mirroring, and a screenshot shows a reminder not to share it.

**Backup storage**

- Backups moved into the app's own folder; by default they are hidden from the Files app and left out of iCloud and computer backups. Both can be turned on in Settings › Backup Storage.
- Upgrading from 0.7.0 migrates existing backups, the recycle bin and history automatically.

**Backup and restore**

- Backup and restore each use a single flow panel with step-by-step progress.
- An app's backups are shown on a timeline, with a new backup detail page.
- Backups are checked in full before a restore; a failed restore returns to the data from before.
- Redesigned Batch Backup progress and results screens.
- If data keeps changing during a backup, you are asked to check whether the app is still running.

**Performance**

- Apps screen scan: much faster.
- Large Files, first open: much faster.
- Reopening Large Files and Find Files: much faster.

**Settings**

- Settings is grouped into Backup, Security, Application, Storage & Cleanup and About.
- New **Backup Encryption** page: key status, verification before opening, recovery password, key reset.
- App Index and clearing it are one row; Check for Updates is a button next to the version.

**Other**

- Select All and Clear Selection in Cleaner are one switch.
- App icons look the same on every screen.

**Fixes**

- Fixed half-deleted backups being left behind when deleting a backup was interrupted.
- Fixed stuttering when scrolling the app picker.
- Fixed a few special files making a whole backup fail.
- Fixed backups missing files, and restores being refused, when file names contain Korean, Japanese or accented letters.
- Fixed a false "the target Library changed after the safety backup" when restoring a quick backup.
- Fixed apps being reported as restricted by mistake.
- Fixed the red dot on the tools button staying on after the tools menu was opened.
- Fixed a false "an operation is in progress" message when opening the app.

**Upgrade notes**

- Wi‑Fi Migration needs 0.7.1 or later on both phones.
- Do not go back to 0.7.0 after upgrading: it cannot open encrypted backups or find the new backup location.
- Deleting WQManager deletes its backups; to change phones, use Wi‑Fi Migration or export with a password.
- Recovery and export passwords cannot be recovered.
## New in 0.7.0

0.7.0 is a full redesign of the interface. It also connects the backup and history workflows, and makes restore, the recycle bin and backups safer and more reliable.

**Apps**

- An overview card at the top shows how much space all apps' data takes and how much of the iPhone is in use, with Storage Changes and Backups cards and a way into the tools below it.
- Tap an app and its actions slide up from the bottom. **At a glance** in that panel shows the 7-day change, backups, cache and recycle bin; tap any tile to go straight to it.
- The list has more sort orders, and the cards at the top tuck away while you search so the keyboard no longer covers the results.
- Apps with short names now show their real names instead of their Bundle ID.
- On iOS 26, Apple's own apps use the icon the system has already rendered, so their glyphs no longer go missing; icons that are still loading show a placeholder shimmer.

**Tools**

- A new Tools screen brings together Storage Changes, Large Files, Find Files, Batch Backup and Shared Data.
- Find Files now matches and sorts in the background, so typing stays smooth while it scans.

**Backups**

- The overview can be grouped by app or by time, and every app has its own backup list.
- New Backup and Back Up Current Data mean you no longer have to find the app on the Apps screen first.
- Choose Verify Backup Contents to check that a backup is intact; each version shows when it was last verified.
- Backups that cannot be read are gathered under Anomalous Backups, with the reason.
- You can now restore straight from Backups: the app is looked up on the device by Bundle ID first, then Restore Center opens.
- Quick backups no longer include `Library/Caches`, matching Apple's own backups.
- Files that change while a backup is running are read again instead of failing the whole backup.
- Batch backups now run one after another in a queue, and when a backup or an import finishes you are shown what you can do next.

**Cleaner**

- The space you have selected is shown live in the ring and the bottom bar.
- Cleaning is confirmed with a long press to avoid accidental taps, and progress is shown app by app.
- When cleaning finishes, you can jump straight to the operation history.
- Switching to another tab no longer stops a clean or a scan; it carries on in the background.

**History and Settings**

- Tap a record to see the details of that operation; swipe left to delete it or to copy its path or error.
- History, Settings and the consent screen have the new look; the consent screen is split into sections and opens the full documents.

**Safety**

- Restoring, repairing an interrupted restore, and moving items into or out of the recycle bin are refused while the target app is running.
- When iOS cannot tell whether an app is running, you are asked to confirm it is closed before anything continues.
- Moving items out of a shared container whose apps are not known also asks for confirmation first.
- The recycle bin checks items before deleting them and tells you when a deletion fails.

**Other improvements**

- The tab bar shrinks as you scroll, and tapping the current tab again scrolls back to the top.
- Fixes apps not being listed, and names appearing garbled, on iOS 26.5.
- Fixes a crash on iOS 26 when the Apps and Backups screens placed the search button.
- The share inbox and the recycle bin now use the App Group the build is actually signed with.
- Simplified Chinese interface; borders update when you switch between light and dark appearance.

## New in 0.6.2

- **Restore Center** opens from an app in **Apps** and lists its backups newest
  first. It verifies the package before showing what restoring would add,
  replace or clear, so the decision is made on evidence rather than on a
  filename.
- **Wi-Fi Share** sends a single file version from **Find Files** to another
  device on the same network, by QR code or link. The session ends after 15
  minutes or as soon as you leave the screen.
- **Wi-Fi Transfer** packages a whole backup for a new device. The receiver
  scans, reads the code from a photo, or pastes the transfer code, checks the
  SHA-256 digest, verifies the manifest and contents, and then shows the restore
  preview.
- A `wqmanager://receive` link — the one the system Camera produces from a
  transfer QR code — opens the receiver directly. Only codes that pass
  `WQMMigrationCode` validation are accepted.
- **Read Code from Photo** in the receiver finds a transfer code in a screenshot
  or photo. It reads QR codes only and refuses images over 40 MB.

## New in 0.6.1

- **Apps → App tools → Shared Containers** lists the App Groups it discovers,
  with identifiers, measured sizes when available, and ownership evidence.
- Readable App Groups offer **Move to Recycle Bin** for selected items. The
  confirmation explains the impact on other apps that may share the group.
  Extension containers support browsing and exporting when readable.

## New in 0.5.1

- Shared containers: read-only overview of App Group and extension containers,
  one row per container identity, with the evidence behind every owner and an
  explicit "unknown" section.
- Folder usage: the directory screen lists the largest folders right away; record
  two snapshots to compare them and locate folder growth.
- The Apps scan keeps running when you leave the tab, and its progress banner no
  longer follows you to other screens.

## New in 0.5.0

- Global file search across accessible apps, with streaming results, type and
  size filters, path/size/newest sorting, previews and jump-to-folder.
- Storage changes now compare the previous scan or the last 7/30 days, add an
  all-app trend chart and a net-change summary, and keep the per-app history.
- File audit and export center: large-file and duplicate review, SHA-256
  duplicate confirmation per app, keep-one-per-app cleanup, and exports that
  can be shared or saved to Files and are recorded only after completion.
- Safety and consistency fixes: cross-app duplicate groups no longer imply a
  safe replacement, duplicate cleanup never selects the last copy in an app,
  export staging is cleaned on cancel/failure, and interrupted operations are
  shown as interrupted after relaunch.

## New workflows in 0.4.0

- Apps → App tools: storage changes (60 scan snapshots, growth ranking and per-app
  trends) and serial batch quick/full backups. Unknown sizes and changed containers
  start a new history series. Growth does not mean reclaimable space.
- App action sheet → Find files: filename/path search, size ranking, extension and
  minimum-size filters, previews and a jump to the containing folder. Indexing is
  bounded to 50,000 files / 100,000 entries; up to 1,000 results are shown and
  incomplete scans are labeled.
- Custom backups: browse and select up to 128 directories inside Documents,
  Library or tmp. Restore replaces only those directories, preserving siblings.
  Selecting only Documents may omit settings and sign-in state.
- Backup menu: notes, important-backup protection, content browsing and comparison.
  Protection survives export/import, excludes a backup from retention counts and
  must be removed before deletion. Protection is enforced by version 0.4.0 and later.
- Compare backups of the same app and directory scope using metadata, or request
  SHA-256 content comparison. Only regular files are compared, excluding empty
  directories, links and special files.
- Existing quick/full backups retain format 2. Custom backups use format 3 and
  require WQManager 0.4.0 or later to import.
- Stopping a batch finishes its active backup first. Keep the app in the foreground;
  backgrounding pauses subsequent jobs. Saved pending/interrupted jobs can be
  resumed explicitly after reopening, using refreshed container identities.

### History badges and empty states (0.4, build 16)

- History status badges keep their full width; when space is tight the secondary
  line wraps or truncates instead, so 成功/已回滚 are never clipped to one character.
  Secondary text is limited to two lines.
- A stale app index now shows "· 下拉可重试" in the warning colour, so a failed
  refresh no longer looks like a neutral caption.
- 清理 hides the selection count and quick filters when nothing is eligible, and
  tapping the empty card starts a new scan.
- Backup rows read 今天/昨天/date plus the time, which makes several backups of the
  same app easier to tell apart.

### Performance and inspection (0.4, build 15)

- App scans publish results progressively; App actions → Refresh this app updates
  one measurement after checking identity, without adding a whole-scan history sample.
- File search filters a sorted index on a worker queue after a 180 ms debounce.
  Text/JSON reads and thumbnail decoding also run off the main thread; image
  previews are capped at 4096 pixels.
- Open a plist or SQLite database from file preview to make a private working
  copy. The header decides the format, so `.plist`, `.db`, `.sqlite`, `.sqlite3`,
  `.sqlitedb` and extensionless databases such as `Envelope Index` all work.
  Close the source app first and keep the screen open while copying: the banner
  can cancel a copy at any point and drops the partial workspace. Binary/XML
  plist trees show 200 items per page; SQLite exposes ordinary tables, schema and
  100-row pages, and past-the-end pages are reported as the last page.
- Limits: plist 8 MiB; database + WAL 512 MiB; values 4 KiB, BLOB size summaries.
  Export one selected table as CSV, up to 10,000 rows / 16 MiB using those same
  value bounds. Changing inputs and active rollback journals stop inspection;
  partial CSV exports are removed. Source databases are never opened by SQLite.
- Access diagnostics are also available from App actions and backup/restore errors.
- GitHub Actions runs configuration checks, portable tests and simulator UI flows.

See [the next WQ capability plan](docs/NEXT_STEPS_WQ.md) for future research.

### Access diagnostics (0.4, build 14)

Settings → Access capabilities shows runtime App Group signing evidence, the
device and exact OS build. Choose one app from the existing index to check the
token stage, container identity, directory opens/listings and file-read samples.
Failures suggest refreshing the index, preserving App Groups when re-signing,
or exporting a report for investigation.

Each directory checks at most 64 direct entries. Documents, Library and tmp
each attempt a read of up to one byte from one regular file. Empty directories
leave file reads untested; successful samples do not establish full-container
access. Shared App Groups, extensions, system containers and writes remain
untested. The existing WQ grant flow temporarily uses the tool's own App Group
cache; diagnostics do not write to the target app or start a full-disk scan.

The share button exports a local JSON report with environment evidence, failure
stages and numeric error codes, excluding app names, bundle IDs, paths, tokens,
raw logs and file contents. Simulator and synthetic samples are explicitly
marked. The displayed version is 0.7.1, build 10; release revisions remain
available for tags and update checks.

## Icons on stock iOS

iOS does not let an unentitled third-party app ask IconServices for another
app's icon. On a stock device the system returns:

- `LaunchServices`: `-54 "process may not map database"`, and only a generic
  placeholder record for icon queries;
- `iconservicesagent`: `-609 "Client is disallowed from making such an icon
  request"`.

The only allowed requests are the client's own icon, first-party icons and
CoreType icons. WQManager therefore:

1. tries the local icon sources it is allowed to use;
2. fingerprints and rejects the generic grey placeholder (it is identical across
   apps, which is a reliable signal);
3. for App Store apps, fetches the official artwork from Apple's public iTunes
   Lookup API by bundle ID;
4. otherwise shows a letter tile.

So an app installed through a third-party signing service (no App Store ID) can
still show a letter tile: there is no local icon we are allowed to read and no
public artwork to fetch.

## Requirements

- Documented build environment: Xcode 27.2 with the iOS 27.2 SDK.
- iOS 26.0+ deployment target.
- A signing identity for device builds; the App Group entitlement
  `group.mumu.wqmanager` is required by both the app and the share extension.
- For Xcode device builds, enabling App Groups requires a paid Apple Developer
  account. See [Building](docs/BUILDING.md) for device builds and release artifacts.

## Build

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild \
  -project WQManager/WQManager.xcodeproj \
  -scheme WQManager \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/WQManager-DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build
```

Then install the product on a booted simulator:

```sh
xcrun simctl install booted \
  /tmp/WQManager-DerivedData/Build/Products/Debug-iphonesimulator/WQManager.app
xcrun simctl launch booted mumu.pduola.WQManager
```

For device builds, signing, the App Group, the share extension and
troubleshooting, read [docs/BUILDING.md](docs/BUILDING.md).

## Project layout

```
WQManager/
  WQManager.xcodeproj/           JSON Xcode project
  WQManager/                     main app sources
    WQAccess.m                   App Group container queries + sandbox tokens
    WQLaunchServices.m           Launch Services display-name lookup
    WQMAppScanner.m              app enumeration and sizing
    WQMAppIconService.m          icon resolution, placeholder detection, remote fallback
    WQMBackupService.m           quick/full backup orchestration
    WQMBackupStore.m             backup store + manifest validation
    WQMRestoreService.m          restore, safety backup, rollback, recovery journal
    WQMBackupArchiveService.m    .wqbackup export/import
    WQMCacheService.m            cleaner scan + per-directory selection model
    WQMCleanerViewController.m   cleaner UI, confirmation flow
    WQMHistoryViewController.m   grouped operation history
    WQMSettingsViewController.m  settings, licenses, credits
    WQMCreditsViewController.m   third-party credits with avatars
    Base.lproj/, zh-Hans.lproj/, en.lproj/   storyboard + strings
  WQManagerShare/                share extension (.wqbackup inbox)
scripts/prepare_ci_project.rb    CI project generator for hosted runners
docs/                            architecture, building, FAQ, screenshots
```

## How it works

The short version: an app's data container lives at
`/private/var/mobile/Containers/Data/Application/<UUID>`. A third-party process
cannot open it. WQManager uses the App Group container query API with the
`Library/Caches` path trick from `worse_query` to obtain a sandbox extension
token for that container, consumes the token, and then performs normal POSIX
I/O. The per-app Cleaner re-checks the container's device/inode, canonical path
and symlink ancestry before deleting cache or temporary files.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full design, the backup
package format, the restore state machine and the threat model.

## Privacy

- No telemetry, no accounts, no servers operated by this project.
- Backups, selected files, and reports stay local until you explicitly export or
  share them.
- Icon lookup sends the bundle ID to Apple's public iTunes Lookup. The manual
  **Check for Updates** action contacts GitHub. See [FAQ](docs/FAQ.md).
- Operation history and diagnostic logs are stored locally inside the app
  container.

## Limitations

- iOS 26 or later.
- Access to App data, App Groups and extension containers depends on the OS,
  signing and the available container permissions. System directories, other
  apps' bundles and SpringBoard caches are out of scope.
- Restore writes back to the same app (same Bundle ID). Copying data from one
  app into another is not supported.
- Backups are plain directories that anyone with the files can read.
- Backups in the old encrypted format cannot be opened any more; they are
  listed only so they can be deleted. Deleting WQManager deletes its backups.
- Do not downgrade to 0.7.0: it does not see the new storage location.
- Third-party icons depend on system policy; see
  [Icons on stock iOS](#icons-on-stock-ios).
- The interface is designed for iOS 26; later releases may behave differently.

## Credits

WQManager would not exist without these projects and people.

| | Author | Project | Contribution |
|---|---|---|---|
| <img src="docs/images/avatars/kolbicz.png" width="44"> | [kolbicz](https://github.com/kolbicz) | [WQFiles](https://github.com/kolbicz/WQFiles) | Container access, container enumeration, Launch Services display-name lookup and filesystem safety helpers (GPL-3.0-or-later). |
| <img src="docs/images/avatars/forcequitos.png" width="44"> | [Taj C (forcequitOS)](https://github.com/forcequitOS) | [worse_query](https://github.com/forcequitOS/worse_query) | The sandbox-extension technique that makes container access possible (GPL-3.0-or-later). |
| <img src="docs/images/avatars/murk-sus.png" width="44"> | [murk-sus](https://github.com/murk-sus) | [KAMUI](https://github.com/murk-sus/kamui-escape) | Design reference for container enumeration with `fsgetpath`. |
| <img src="docs/images/avatars/huamidev.png" width="44"> | [huamidev](https://github.com/huamidev) | [GestaltX](https://github.com/huamidev) | Reference for the about page, licensing display and bilingual documentation. |
| <img src="docs/images/avatars/joihouse.png" width="44"> | [JoiHouse](https://github.com/JoiHouse) | [WQManager](https://github.com/hseons/WQManager) | Interface redesign and day-to-day maintenance. |

Apple frameworks used: UIKit, Foundation, LaunchServices (public APIs),
CoreUI/IconServices (private, only through `dlopen`-guarded runtime lookups),
UniformTypeIdentifiers, Security and System.

Full third-party license texts and notices: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Issues and pull requests are welcome. Please read
[CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md) first.

## License

WQManager is free software: you can redistribute it and/or modify it under the
terms of the **GNU General Public License, version 3 or later**. See
[LICENSE](LICENSE).

Because WQManager is derived from GPL-3.0-or-later code, any distributed fork
must remain GPL-3.0-or-later and keep the upstream notices.

## Disclaimer

Use at your own risk. This software deletes and overwrites app data by design.
Read [DISCLAIMER.md](DISCLAIMER.md) and [SAFETY.md](SAFETY.md) before using it.
