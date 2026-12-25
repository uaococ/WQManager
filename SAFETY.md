# Safety

WQManager reads and writes other apps' data. A bug can corrupt that data, so
keep an independent backup before you start.

## Scope

The Cleaner tab removes only `Library/Caches` and `tmp` inside selected app data
containers. Space Lens and Shared Containers offer separate actions to move
selected items to the WQManager recycle bin. Moving items out of an App Group
makes them unavailable to every app that shares that group. Extension containers
are read-only. System directories, SpringBoard caches and the Keychain are
outside the scope of these operations.

## Wi-Fi sharing and transfer

Wi-Fi Share and Wi-Fi Transfer stay on the local network. While a session is
open, the app listens on the Wi-Fi interface and anyone who has the link can
download the item you chose, so start one only on a network you trust, and stop
it when you are done. Sessions end by themselves after 15 minutes, or as soon as
you leave the screen, background the app, or the Wi-Fi connection changes. Wi-Fi
Both are plain HTTP: anyone on the network who has the link or the transfer
code can download what you chose. The migration QR code is hidden while the
screen is recorded or shared, and a screenshot of it should not be sent to
anyone.

## Backups

Backups are plain folders: anyone with the files can read them. Keep in mind:

- Backups in the old encrypted format cannot be opened any more. They are
  listed as an unsupported old format so they can be deleted, and nothing else
  can be done with them.
- Deleting WQManager deletes its backups. Do not downgrade to 0.7.0.

## Destructive operations

Cleanup, moving files, deleting backups and restore all change data. Review the
selected items and the confirmation before proceeding. The shared-container
browser also requires typed confirmation for folders and batches.

## Checks

The Cleaner tab checks the allowed directories, container identity, and path
before removing cache or temporary files.

Restore also validates the backup manifest, takes a safety backup first, and
rolls back on failure.

## Close the app

Close the target app before backup, restore, or cleanup. While an app is running
its files can change, so a copy may not be consistent, and the app may write its
old state back afterwards.

WQManager refuses to restore, repair an interrupted restore, move items to or
from the recycle bin, or back up an app it sees running, and cache cleanup skips
it. iOS does not always say whether an app is running. When it does not, you are
asked to confirm the app is closed before anything is written; the same applies
to a shared container whose apps are not known. Your confirmation stands in for
the system's answer, so close the app in the App Switcher before you confirm.
