# Building and running WQManager

## Requirements

- macOS with Xcode **27.2** and its iOS 27.2 SDK for the documented local build.
- Deployment target: **iOS 26.0**.
- Simulator for UI work; a physical iOS 26+ device for container access.
- For Xcode device builds, enabling App Groups requires a signing identity and a
  team with that capability. See [Apple's iOS capability matrix](https://developer.apple.com/help/account/reference/supported-capabilities-ios).

## Identifiers used by this repository

| Item | Value |
|---|---|
| Main app bundle ID | `mumu.pduola.WQManager` |
| Share extension bundle ID | `mumu.pduola.WQManager.Share` |
| App Group | `group.mumu.wqmanager` |
| Scheme | `WQManager` |
| Deployment target | `26.0` |
| Marketing version | `0.7.0` (build `8`, release revision `0.7.0`) |

If you fork the project, change the bundle identifiers, the App Group, and the
entitlements of **both** targets to your own values. The app and the share
extension must share the same group.

## Simulator build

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

Install and launch:

```sh
xcrun simctl install booted \
  /tmp/WQManager-DerivedData/Build/Products/Debug-iphonesimulator/WQManager.app
xcrun simctl launch booted mumu.pduola.WQManager
```

On the simulator the sandbox is mostly disabled, so container access and some
icon paths succeed even where a stock device would refuse them. Do not treat
simulator icon results as device evidence.

## Device build

1. Open `WQManager/WQManager.xcodeproj` in Xcode.
2. Select both targets and set your Team under **Signing & Capabilities**.
3. Replace the bundle identifiers and App Group with your own.
4. Keep the App Group capability on both the app and the share extension.
5. Build to your device.

Command-line device builds need a provisioning profile:

```sh
xcodebuild \
  -project WQManager/WQManager.xcodeproj \
  -scheme WQManager \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  CODE_SIGN_STYLE=Automatic \
  build
```

The repository does not ship signing material. `dist/` (local IPAs and
entitlements) is ignored by Git.

### App Groups after re-signing

A re-signed build only keeps `group.mumu.wqmanager` if the provisioning profile
carries it. iOS silently drops the key otherwise, and the app then sees zero
shared containers while extension containers still list from LaunchServices —
it looks like an empty device, not a signing problem. Sideload tools that reuse
one shared profile keep only the App Groups registered in that profile, which is
why another app signed with the same tool can see its own group and this one
cannot.

Verify on the device instead of guessing:

- **App共享容器 (Shared Containers)** names the App Groups the build
  actually holds, or says `none`.
- **Settings → 访问能力 (Access)** reports `AppGroupEntitlementCount`,
  `AppGroupIdentifiers` and `UsableAppGroup`.

To keep the group: register `group.mumu.wqmanager` in the developer account,
enable it on both bundle identifiers, download a fresh profile, and sign both
the app and the share extension with it.

## Release IPA

Release IPAs use the name `WQManager-<marketing-version>.ipa`. The
[0.6.2 release](https://github.com/hseons/WQManager/releases/tag/v0.6.2)
lists `WQManager-0.6.2.ipa` as the `ldid`-signed artifact, with build `8`, the
original bundle identifier and a separate SHA-256 file. Unsigned local build
outputs are intermediate artifacts. For an Xcode device build, use the
development signing instructions above. Access capabilities shows the App Group
state of the build that is actually installed.

### Who signs, and with what

The shipped IPA is `ldid`-signed: no certificate, no profile, no App ID
registration, and the bundle identifier stays exactly as built. `ldid` writes a
signature from the entitlements XML passed with `-S`, and the sandbox hands out
App Group access based on that string — so the recycle bin, the share inbox and
the shared-container browser keep using the container the shipping build expects.

```sh
scripts/sign_ldid.sh dist/WQManager-0.7.0.ipa            # defaults to group.mumu.wqmanager
scripts/sign_ldid.sh dist/WQManager-0.7.0.ipa group.you.own
scripts/sign_ldid.sh .work/DerivedDataLdid/Build/Products/Release-iphoneos/WQManager.app
```

The script signs the share extension first, then the app, writes
`dist/WQManager-<marketing-version>.ipa` plus a `.sha256` file, and fails if the
App Group entitlement is missing afterwards. It overwrites the IPA of the same
version — hand the release artifact aside before re-signing under a different
build. `ldid -e <binary>` prints the entitlements it wrote;
`codesign -v` reporting "code object is not signed at all" is expected for a
fake-signed binary.

Build the unsigned payload with:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project WQManager/WQManager.xcodeproj -scheme WQManager \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath .work/DerivedDataLdid \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    DEPLOYMENT_POSTPROCESSING=YES \
    build
```

`DEPLOYMENT_POSTPROCESSING=YES` is what makes a plain `build` strip the
binaries: the project asks for stripping, but Xcode only does it on an archive
or with this setting. Without it the symbol table ships inside the app (about
0.9 MB of the main binary, some 160 KB of the IPA). The dSYM is written either
way, so crash logs still symbolicate.

`CURRENT_PROJECT_VERSION` comes from the project file; pass
`CURRENT_PROJECT_VERSION=n` to override it for a one-off build, and remember that
`WQMReleaseVersion` in `Info.plist` follows `MARKETING_VERSION`, so a build that
only bumps the build number still reports the same release revision.

## Debug switches

There are none left: the former `WQM_UI_*` fixture/environment hooks and
`WQM_ICON_REMOTE` were removed with the screens they drove (history, large
files, the Space Lens bubble map and multi-select). Screenshots are captured
manually from a simulator or device with sample data. The only build-time
switch is scan timing, below.

### Scan timing

Debug builds also write scan timings (`WQMPerf`, see
[ARCHITECTURE.md](ARCHITECTURE.md#scan-timing)). To time a release-speed build
on a device, build Release with the timing compiled in:

```sh
xcodebuild -project WQManager/WQManager.xcodeproj -scheme WQManager \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO 'GCC_PREPROCESSOR_DEFINITIONS=$(inherited) WQM_PERF=1'
```

Each line is printed as `[WQ] perf …` (visible with `devicectl --console`) and
appended to `Documents/perf-latest.log`, which every launch starts afresh. To
copy it off a device:

```sh
xcrun devicectl device copy from --device <UDID> \
  --domain-type appDataContainer --domain-identifier mumu.pduola.WQManager \
  --source Documents/perf-latest.log --destination perf-latest.log
```

A normal Release build contains none of it. The home screen shows the cached
list first and then rescans, so pull to refresh to time a fresh Apps scan.

## Troubleshooting

### `Failed to write Objective-C generated asset symbols`

Symptom:

```
Assets.xcassets: error: Failed to write Objective-C generated asset symbols.
You don't have permission to save the file "GeneratedAssetSymbols.h"
in the folder "DerivedSources"
Operation not permitted
```

The asset compiler (`actool`) could not write its generated symbol files into
the build's `DerivedSources` directory. This is a build-environment problem, not
an asset-catalog problem. In order:

1. Quit Xcode and delete the project's DerivedData:
   `rm -rf ~/Library/Developer/Xcode/DerivedData/WQManager-*`
2. Reopen the project and do a clean build.
3. If it persists, restart the build service:
   `pkill -f XCBBuildService`
4. Check disk space and file ownership of
   `DerivedData/WQManager-*/Build/Intermediates.noindex/.../DerivedSources`.
5. As a last resort disable symbol generation:
   `ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS=NO`.

### Third-party icons are letter tiles

Expected on stock devices: iOS refuses third-party icon requests
(`-609`). The app then tries App Store artwork; apps without an App Store ID
remain letter tiles. See the README section "Icons on stock iOS".

### `wq_grant` fails for an app

Container access depends on the App Group + `worse_query` extension trick. Make
sure both targets carry `group.mumu.wqmanager`, the app is signed with a valid
profile, and the device was not logged out/restarted in a way that invalidated
the extension. Then clear the index from Settings → 清除索引和图标缓存 and pull to refresh on the home screen.

### Backups appear but restore refuses

Restore requires the same bundle ID to be installed, closed and identity-verified.
Stale identity data after an app update is handled by re-scanning.

Hosted macOS runners use Xcode 26+ and an isolated conventional project generated
from `project.xcproj` settings. `scripts/prepare_ci_project.rb` needs the pinned
`xcodeproj` gem (1.27.0), copies only the two source folders into a new destination,
and includes the share extension, shared inbox source, localized resources and
SQLite linkage. It never edits the main Xcode 27.2 project. CI builds this copy. For a local check:

```sh
gem install xcodeproj --version 1.27.0 --no-document --user-install
ruby scripts/prepare_ci_project.rb /tmp/WQManager-CI
xcodebuild -project /tmp/WQManager-CI/WQManager.xcodeproj -scheme WQManager \
  -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```
