# FAQ

## General

### Does WQManager require a jailbreak?

No. The app's tools cover accessible app data, App Groups and extension
containers. Access varies with the OS and installed signature. System data,
SpringBoard caches, daemons and the Keychain are outside the app's scope.

### Which iOS versions are supported?

iOS 26.0 is the deployment target. Container access depends on the OS build and
installed signature. The documented local build uses Xcode 27.2.

### Does it work on iPad?

The UI is Universal and the app runs on iPad, but the device was primarily
tested on iPhone. Container access is the same.

### Is my data uploaded anywhere?

Backups, files and reports stay on the device until you export or share them.
Icon lookup sends the bundle ID to Apple's public iTunes Lookup. Manual update
checks contact GitHub. In a Debug build, launch with `WQM_ICON_REMOTE=0` to
disable the icon lookup.

Wi-Fi Share and Wi-Fi Transfer never leave the local network: the app listens on
the Wi-Fi interface for the length of one session and the receiving device
downloads directly from it. Nothing is uploaded to a server, and both features
stop on their own when the session ends.

## Icons

### Why do some third-party apps show a letter instead of an icon?

Stock iOS refuses third-party icon requests to unentitled apps
(`-609 "Client is disallowed from making such an icon request"`). WQManager
discards the shared grey placeholder the system returns, then tries App Store
artwork by bundle ID. Apps installed through third-party signing services have
no App Store ID, so they fall back to a letter tile. A platform limitation, not
a bug.

### Does the app keep retrying icons every launch?

Resolved icons are cached in memory and on disk for 7 days. Failed App Store
lookups are negatively cached for 7 days so the app does not hammer the network.

## Backups and restore

### What is a quick backup vs. a full backup?

Quick: `Documents` + `Library`, without `Library/Caches`. Full: `Documents`,
all of `Library` including `Library/Caches`, and `tmp`. Some apps keep offline
content (downloaded videos, maps) in `Library/Caches`; use a full backup when you
want that kept. Restoring a quick backup leaves the app's cache empty, and the
app rebuilds it.

### Can I restore a backup to a different app?

No. Restore writes back to the same app (same Bundle ID) on the same device.
Copying data into a different app is not supported.

### Can I move a backup to another device?

Yes, two ways:

- **Wi-Fi 迁移 / Wi-Fi Transfer** — open a backup's action menu and choose it.
  The sender shows a QR code and a transfer code; on the new device open
  Backups → 接收备份, scan the code, read it from a photo, or paste it, and the
  app downloads, verifies the SHA-256 digest, checks the manifest and contents,
  and then shows the restore preview. Both devices must be on the same Wi-Fi
  network. The transfer is plain HTTP on the local network, so use a network
  you trust and let only the receiving phone scan the code. A code from the
  old sealed transfer is recognised and you are asked to update the sender.
  A transfer stops as soon as either device leaves the screen, backgrounds the
  app, or 15 minutes pass.
- **Export a `.wqbackup` file** — save it through Files, move it by any means,
  and import it on the other device.

Either way the target app and bundle ID must match.

### The camera cannot scan the code. What else works?

Tap **从照片识别迁移码 / Read Code from Photo** in the receiver and pick a
screenshot or a photo of the sender's QR code. The app reads QR codes only, from
the first frame that carries one, and accepts nothing that fails
`WQMMigrationCode` validation. Photos over 40 MB are refused; very large images
are downscaled before decoding. Copying and pasting the code into **粘贴迁移码**
always works as the last resort.

### Why does Wi-Fi Transfer say my network address is not suitable?

The transfer code only accepts private address space: `10.x`, `172.16–31.x`,
`192.168.x` or `169.254.x` over IPv4, and `fc00::/7` over IPv6. A network that
hands the device a global unicast IPv6 address only is refused, because the app
cannot tell it apart from a public address. Use the export/import path there.

### What does Restore Center add over just restoring?

It shows the evidence first. From Apps → an app you get that app's backups
newest first; opening one verifies the package and lists, per directory, whether
restoring would add it, replace its contents, or clear it because the backup
does not carry that directory. The continue button stays disabled while the
package fails verification or any directory cannot be compared. It does not skip
the typed-name confirmation or the automatic safety backup — it narrows what you
are agreeing to.

### Can I share a single file to another device without sending a whole backup?

Yes. Backups → 找回文件 (Find Files), pick a file version, then Wi-Fi 分享. The
other device scans the QR code or opens the link and downloads that one file.
The session ends after 15 minutes, or as soon as you leave the screen or
background the app. The transfer is plain HTTP on the local network — do not use
it on a network you do not trust.

### Is the backup encrypted?

No. Backups are plain folders that anyone with the files can read. Keep the
device and any exported `.wqbackup` files somewhere you trust.

### What about backups in the old encrypted format?

They cannot be opened any more. They are listed as an unsupported old format
so they can be deleted, and nothing else can be done with them: no restore,
browse, check, export or transfer. Deleting WQManager deletes its backups as
well; to move to another iPhone, use Wi-Fi Transfer or export.

### Can I go back to 0.7.0?

Do not. 0.7.0 does not see where 0.7.1 keeps backups.

### Why does restore ask me to close the app?

Writing into a live container while the app has files open can corrupt state.
WQManager verifies the target process is gone before writing, takes a safety
backup, and writes a recovery journal so an interrupted restore can be rolled
back or recovered.

## Cleaning

### Which directories are cleaned?

The Cleaner tab handles `Library/Caches` and `tmp` in selected app data
containers. Each directory can be selected separately. The separate Shared
Containers browser offers to move selected items in readable App Groups to
the recycle bin, with a confirmation describing the impact on shared apps.

### Why is the cleaned size smaller than what iOS Settings shows?

iOS Settings includes other categories (documents, app bundles, shared
containers). WQManager only reports the cache and temporary directories it is
allowed to touch.

### Can I skip the typed confirmation?

Yes: Settings → Data → "Clean confirmation". When off, cleaning still requires
the scope confirmation, but no typing.

## Privacy and safety

### What happens if I delete something important?

Cache and temporary files are, by contract, regenerable, but some apps keep
offline content in `Library/Caches`. Read [SAFETY.md](../SAFETY.md); take a
backup first if you are unsure.

### Does the app collect diagnostics?

Only local logs. Icon diagnostics are opt-in (debug builds) and written inside
the app container. Nothing is transmitted.

### Why does the app show "limited" for some apps?

Some containers cannot be opened (permission denied, protected data class, or
the token was refused). Those apps are marked as limited and destructive actions
are disabled for them.

## Development

### The build fails with "Failed to write Objective-C generated asset symbols"

See [BUILDING.md](BUILDING.md#troubleshooting). It is an `actool` file-permission
problem, usually fixed by clearing DerivedData.

### How do I regenerate the docs screenshots?

Run a Debug build on an iPhone simulator with `WQM_UI_FIXTURES=1`,
`WQM_UI_APPEARANCE=light` and `WQM_ICON_REMOTE=0`. Set `WQM_UI_FIXTURES_TAB` to
`0` for Apps, `2` for Cleaner, `3` for History or `4` for Settings. To show the
version footer, also set `WQM_UI_SETTINGS_SCROLL=1` on the Settings launch.
When launching through `simctl`, prefix those environment variables with
`SIMCTL_CHILD_`. Capture the screen with `xcrun simctl io <udid> screenshot
<output.png>`. The UI test data label is expected on sample lists.
