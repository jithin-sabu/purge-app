# Security Policy

Purge is an open-source macOS app that deletes files, so security and safety
are the whole point. This document explains how the app protects you, what it
runs as root, what it sends off your Mac, and how to report a problem.

## Reporting a vulnerability

If you find a security issue, a safety gap in the deletion logic, or a path
that could be deleted when it shouldn't be, please report it.

- Open a [private security advisory](https://github.com/jithin-sabu/purge-app/security/advisories/new), or
- Email the maintainer at the address listed on the GitHub profile.

Please do not open a public issue for a security or data-loss vulnerability
until it has been addressed. For non-security bugs, a normal issue is fine.

I aim to respond within a few days. This is a solo, free project, so please be
patient, but safety reports get priority over everything else.

## How Purge protects you

- **Trash by default.** Files and folders are moved to the macOS Trash, so
  you can put them back until you empty it yourself. Purge has no button that
  empties the Trash. If you turn on a switch in Settings, which is off until
  you do, the finished screen of a clean you start can delete for good what
  that clean moved to your Trash, once you confirm. Purge
  remembers each item's identity on disk, not only its name, and leaves alone
  anything you put back or replaced. Past that it works like Empty Trash: an
  item is deleted even when an app still has it open, or when something was
  written or added to it after the clean. A file or folder with a locked or
  protected part stays whole, and the screen lists it with the reason. A
  folder that Purge empties entry by entry is judged entry by entry, so its
  other entries can be deleted while a locked one stays. This needs Full
  Disk Access.
  Some removals are for good from the start. iOS simulators
  and simulator runtimes go through Xcode's `simctl`. Xcode's optional Metal
  Toolchain goes through `xcodebuild -deleteComponent`, and Xcode downloads it
  again when a project needs it. Time Machine local
  snapshots go through `diskutil apfs deleteSnapshot`, one snapshot at a time
  on the startup disk; Purge asks first and keeps the newest snapshot, every
  one kept from a backup, and any that is in use or that macOS protects. The
  Apple
  Intelligence models on macOS 27 are released through Apple's own asset
  service and can be downloaded again; see below. Command-line tools and
  Homebrew cask apps you tick for removal through their package manager are
  uninstalled by that manager (`brew uninstall`, `npm uninstall -g`, and so
  on), which deletes them permanently (Purge tells Homebrew not to remove any
  other formula along with them) and, for a cask, runs its own uninstall
  steps (services, helper tools, installer receipts) permanently too; the
  review sheet says so, and a cask app has a Move All to Trash button to take
  the Trash route instead. Docker Desktop's data
  folder goes to the Trash. Purge does not run `docker system prune`.
  Keep Only in iCloud in Large Files (Finder's Remove Download) deletes
  nothing: it drops the copy of an iCloud file on this Mac through
  `FileManager.evictUbiquitousItem(at:)`, and the file stays in iCloud and in
  its folder. Purge does it only for a file you picked that is fully
  uploaded, has no sync conflict, is not set to Keep Downloaded, has not
  changed for five minutes and is not open in an app.
- **Allowlist-based deletion.** Only paths that match an explicit safety
  allowlist are ever eligible for cleanup. Anything not on the list is never
  touched.
- **Never-delete protections.** Critical locations are blocked outright, and
  certain protected folders are only ever cleaned by their contents, never
  removed themselves.
- **You choose what goes.** Purge shows what is reclaimable and you select
  what to clear. The only thing that runs on its own is scheduled cleaning,
  which is off until you turn it on and only clears items marked Safe. The
  first scheduled clean lists what it would move and waits for you to approve
  it.
- **Open source.** The full deletion logic, including the allowlist, is in this
  repo for you to read or build from source yourself.

The full list of what Purge will never touch, every location it is allowed to
clean, and the Safe or Check First label on each item are on the
[safety page](https://purgemac.com/safety). The page is generated from the
app's source at build time, so it always matches the release it names.

When Purge has removed something it should not have, or could have, the
incident, the fix and what would have caught it earlier are written up in
[docs/safety-notes.md](docs/safety-notes.md). Entries are added only when
something real happens.

## What runs as root

Purge has one privileged helper, `io.getpurge.helper`. It is not set up when
you install the app. Purge asks you to enable it only when something you chose
to remove can't be moved without it: an app an administrator installed, or the
files a finished macOS update left in `/System/Volumes/Data/macOS Install Data`. macOS
then asks you to approve it under Login Items in System Settings. You can turn
it off at any time in Purge under Settings > Protected App Removal, or in Login
Items.

The helper does one thing: it moves an approved path into your Trash and hands
ownership of it back to you. It never deletes anything. The code is
in [`PurgeHelper/HelperService.swift`](PurgeHelper/HelperService.swift), and
it checks every request five ways:

- **Only the real Purge app can connect.** macOS checks each connection
  through `NSXPCConnection.setCodeSigningRequirement` and refuses any caller
  that is not the notarized Purge app signed by the same Apple developer team
  ([`PurgeHelper/HelperListenerDelegate.swift`](PurgeHelper/HelperListenerDelegate.swift)).
  The app runs the same check in reverse before it trusts the helper.
- **Only with an administrator.** An administrator's own request goes ahead.
  A standard account's goes ahead only after an administrator types their name
  and password into the macOS dialog the helper asks for, once per request, as
  Finder does. The helper asks for its own authorization right, which needs an
  administrator, is not shared with other apps, and expires at once. It writes
  that rule itself, as root, before every check, so another program can't
  define the right first with a rule that asks for nothing
  (`removalRightDefinition` in
  [`purge/PrivilegedHelper/PurgeHelperProtocol.swift`](purge/PrivilegedHelper/PurgeHelperProtocol.swift)).
  The dialog can stay open for minutes, so the helper checks every path again
  once it closes.
- **Only known locations.** The helper checks every path itself instead of
  trusting the app. It accepts an app bundle in `/Applications` or
  `~/Applications` at any depth, never inside another bundle or package, or a
  direct child of a folder the uninstaller scans for leftovers, such as
  `~/Library/Application Support` or `/Library/LaunchDaemons`. The full list is in
  [`purge/PrivilegedHelper/PurgeHelperProtocol.swift`](purge/PrivilegedHelper/PurgeHelperProtocol.swift).
  macOS keeps its own files in four of those folders, `/Library/Caches`,
  `/Library/Preferences`, `/Library/Logs` and `/Library/PrivilegedHelperTools`.
  There the helper accepts only a name shaped like a bundle identifier, so
  never `DiagnosticReports` or `SystemConfiguration`. It refuses hidden
  entries, Apple's own (`com.apple.…`), the printing system's (`org.cups.…`)
  and bare `.log` files. In `/Library/Preferences` it accepts only a `.plist`
  that is a regular file, and in `/Library/PrivilegedHelperTools` only a
  regular file. It never accepts a real app bundle in a leftover folder.
  The uninstaller also lists apps on drives and in folders the user adds, but
  the app never sends those to the helper, and the helper would refuse them.
  It also accepts a direct child of `macOS Install Data`, never `Locked Files`,
  and only while that folder and everything in it are older than the moment the
  running macOS was installed, from `/Library/Receipts/InstallHistory.plist`.
  The helper reads those dates itself, so it never moves an update that is
  downloaded and waiting
  ([`purge/PrivilegedHelper/MacOSInstallLeftovers.swift`](purge/PrivilegedHelper/MacOSInstallLeftovers.swift)).
- **No symlink tricks.** Paths are opened one component at a time without
  following symlinks, and the move is a single atomic rename, so another
  process cannot swap a checked path for a different one mid-move. A path with
  a `.` or `..` part is refused, not resolved. Folders on the way are opened
  only to pass through, never to list, so the helper does not read your Trash
  ([`purge/PrivilegedHelper/HelperSupport.swift`](purge/PrivilegedHelper/HelperSupport.swift)).
- **No hard-link tricks.** Any account can give a root-owned file, such as a
  LaunchDaemon's plist, a second name in a folder it owns. The helper never
  moves a file that has a second name, never changes the owner of one inside a
  folder it moves, and only moves an app that is a folder (`HelperLinkPolicy` in
  the same file).

The helper also runs only while it is needed. It quits after 30 idle seconds,
and macOS starts it again for the next request, so an update never leaves an
older copy running as root.

## Apple Intelligence models

On macOS 27, Purge can remove the Apple Intelligence models and download them
again (issue #133). This is the one place Purge uses private Apple interfaces
and the one change it makes that outlasts the app:

- **Two private calls**, both to Apple's asset subscription service: one asks
  it to release the model sets, the other asks for them back. They run in a
  separate helper, `io.getpurge.assetworker`, started once per call and gone
  after it, so a change in a future macOS crashes that helper and not Purge.
  When that service refuses or drops the connection, the helper sends the
  same request once more through Apple's `com.apple.siri.uaf.service`, which
  passes it on. From macOS 27.3 the first service refuses every app Apple
  didn't sign, so there each request takes the second route.
  Purge checks that macOS still names each set as expected before sending
  anything, and never sends a release with an empty list, which macOS would
  read as every asset on the Mac.
- **One configuration profile**, which you install yourself in System
  Settings. It only points the model downloads at a path on Apple's download
  server that has nothing under it, so macOS asks, gets refused, and does not
  fetch them again. Purge itself sends nothing there. It stays in Device
  Management until you choose Download Again or remove it there. Download
  Again also asks macOS for the models back. When a removal took nothing, the
  same button reads Remove Profile and only removes the profile. Earlier
  versions used a dead local address instead, which macOS kept retrying,
  and that made macOS updates get stuck. Purge offers Update Profile to
  replace that one.
- **One log read, after a failure only.** When a request fails, Purge reads
  what the asset service, `assetsubscriptiond`, logged meanwhile with
  `log show`, so the row's Details can show it. Private values stay redacted,
  and nothing leaves the Mac unless you copy it into a report.
- **Nothing automatic.** Neither scheduled cleaning nor Clean Safe Items ever
  touches the models.

## Updates

Purge updates itself through [Sparkle](https://sparkle-project.org). Every
update is signed with an EdDSA key that exists only on the developer's machine.
The matching public key is built into the app (`SUPublicEDKey` in
[`purge/Info.plist`](purge/Info.plist)), and Purge refuses any download whose
signature does not match it. Someone who took over the download server, or
updates.purgemac.com, still could not push an update Purge would install.

## Network

Purge connects on its own only for updates: the daily update check and, if you
turn on Download and install updates automatically, the update download. Once a
day it fetches a small XML file (the appcast) from updates.purgemac.com to see
whether a newer version exists. That is a small server that passes on the
appcast from this repo. It counts checks and downloads in aggregate, as daily
totals by Purge version, and stores no IP address or anything else that
identifies you. If it can't be reached, the next check fetches the appcast
straight from this repo on GitHub. Apart from the Purge version, the check sends
nothing about you, your files, or your Mac, and there is no analytics or crash
reporting. With automatic installs on, a new version is downloaded when the
check finds one. The download link goes through updates.purgemac.com so it can
be counted, and the file itself still comes from GitHub releases. Its signature
is checked before it is installed. You can turn the check off in Purge under
Settings > Updates > Check for updates automatically, which also stops the
downloads. Links in the app, such as the GitHub page, open in your browser only
when you click them.

One setting reaches GitHub, and it is off unless you turn it on: Show pull
requests from GitHub, which only appears when the GitHub CLI (`gh`) is
installed. While it is on, each Dev Tools scan runs `gh pr list` once for every
repository with a github.com `origin` that has a worktree Purge can remove.
That sends GitHub the repository's name through your own `gh` sign-in. Purge
stores no GitHub token, and the answer only sets the icons in the git worktrees
card. It never decides what Purge may remove.

## Verifying your download

Each release ships with a `.dmg.sha256` checksum file. Download it into the same
folder as the DMG, then in Terminal:

```
shasum -a 256 -c Purgev*.dmg.sha256
```

This confirms the file you downloaded matches the published release.

The release DMG is signed with a Developer ID Application certificate
(Jithin Sabu, team BX83ZBV95B), notarized by Apple, and stapled.
`scripts/make-dmg.sh` does that signing, notarization, and stapling. The
official Homebrew cask installs the same DMG (`brew install --cask purge`) and
checks its checksum. macOS opens that copy normally. The unsigned build in
GitHub Actions only compiles and runs tests. It is not a download. A copy you
build yourself is not notarized.

To check the signature of the installed release:

```
spctl --assess --verbose /Applications/Purge.app
```

The output should say `accepted` and `source=Notarized Developer ID`.

## Supported versions

Security and safety fixes are applied to the latest release. Please update to
the most recent version before reporting an issue.
