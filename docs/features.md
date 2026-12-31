# Purge in detail

The [README](../README.md) gives the short version. This page covers every feature, setting and shortcut, and what Purge does with your files.

- [Features](#overview)
- [What goes to the Trash and what is removed for good](#what-goes-to-the-trash-and-what-is-removed-for-good)
- [Full Disk Access](#full-disk-access)
- [Updating](#updating)
- [Uninstalling](#uninstalling)
- [Privacy](#privacy)
- [Requirements](#requirements)

## Overview

- **Where your space went**: one bar for the whole disk. Used, free and total come straight from the volume, so they match System Settings. App Caches, Dev Tools, Large Files, installed apps and leftovers from deleted apps each get their own segment, and the rest is shown as everything else
- A row per category with its size and share of the disk. Click one to open its tab
- **Everything else** opens too. Click the row and a page shows what it holds: four figures for what you can do about the space, over a map where each group is a frame with its biggest folders drawn inside, sized by space and coloured by kind. The kinds are space you free in another app (Photos, Mail, Steam, the Trash), your own files (projects, documents), what Purge leaves alone because it doesn't consider it safe to delete (caches off its list, app data no installed app claims), and what macOS manages. Point at a tile to name it, and click it to see what it is, with Show in Finder or the owning app's own way to free it. It is read only: nothing on it moves a file
- **Scan Everything** (⇧⌘R) scans every category, one at a time so the Mac stays responsive. When you open Purge it does the same on its own, unless you turn off **Scan when Purge opens** in Settings. Then Purge opens with the last scan's results, each category scans when you open its tab, and the menu bar icon scans when you click it. Large Files, the app list and leftovers need Full Disk Access. Without it Purge still scans App Caches and Dev Tools, and skips the places macOS protects, such as sandboxed apps' caches
- Each byte is counted once: an app's cache folder counts under App Caches, not again under the app
- **Hidden in System Data**: a card under the categories for space macOS counts as System Data. Its **Time Machine snapshots** row is where you remove local snapshots, and on macOS 27 it also holds the Apple Intelligence models
- **Apple Intelligence models** (macOS 27, Apple silicon): the on-device models macOS files under System Data, with no switch to remove them. Remove releases them through Apple's asset service and installs a profile, which you approve once, so they don't download again. Download Again asks you to remove the profile in System Settings, then asks macOS for the sets Purge removed, in your Siri language. A profile from an earlier version can make a macOS update get stuck, so the row offers **Update Profile** to replace it. The size shown is Apple's figure; Purge records what the disk really gave back. If a removal fails, **Details** says what to try and shows everything macOS answered, and when nothing was removed the button reads **Remove Profile**

## App Caches

Scans `~/Library/Caches`, sandbox container caches (these need Full Disk Access), and common system junk:

- Per-app cache folders with friendly names, brand icons, and a plain-language explanation if you want to read it
- System Junk like application logs, crash reports, macOS installers, and leftover macOS update files
- Large media caches from creative apps like Premiere Pro and After Effects
- **VN projects**: each project in the VN video editor is its own Check First row, with the day it was last edited, its clip count and its size. When VN gives no edit date the day comes from the folder, and a project with no clips, or no count, shows none. VN copies the clips a project uses into it, so the row says they may be your only copies. Projects are never ticked for you and never part of Clean Safe Items or a scheduled clean. A project moves to the Trash only while VN is closed, and only if it's still the project you picked, since VN can reuse a deleted project's number. If it isn't, scan again. To confirm you click the button; pressing Return isn't enough. When VN is open, the confirmation sheet offers **Quit VN**. VN's material folders aren't listed, because Purge can't tell which project still uses them. This needs Full Disk Access
- Duplicate cache locations for the same app merged into a single row
- Results stream in as they are found

## Dev Tools

Five groups in one view:

- **Global dev tool caches**: Xcode (Derived Data, Archives, DeviceSupport, Device Logs), Homebrew, npm, pnpm, Yarn, CocoaPods, Gradle, the Dart and Flutter pub cache, Docker Desktop, VS Code, Cursor, JetBrains, Cargo, Terraform, and more
- **Xcode build folders elsewhere**: build files that `xcodebuild -derivedDataPath` put outside Xcode's own folder, found by Xcode's `info.plist` inside them, never by name. Each folder is its own Check First row naming the project it was built from. A folder holding anything at its top that Xcode doesn't make, one a running program has open, or one a LaunchAgent starts a program from is left alone
- **Git worktrees**: linked worktrees whose commits are already in the default branch, by its history or by a merge or squash commit, or (#530) stay on their branch, which the clean leaves alone, with nothing uncommitted or untracked (ignored files such as `.env` don't count, and go to the Trash with the worktree), no commit missing from its upstream, and no stash made on its branch. Each is its own Check First row, with the Xcode build folders built from it. A worktree is left alone when it is locked, a program is using it, a rebase, merge or bisect is under way in it, another repository or worktree sits inside it, or it is in iCloud or a synced folder. The worktree and its entry in the repository's `.git` folder go to the Trash together, so Git forgets it, and putting both back restores it. If that entry can't follow safely, it stays, and the clean says to run `git worktree prune`. A detached worktree must be in the default branch, since no branch keeps its commits. The card groups worktrees by state, and each group's checkbox ticks every worktree in it. By default the states are git's own: merged, or not merged. With **Settings → Show pull requests from GitHub** on (off by default, shown only when the GitHub CLI is installed), the card also groups by pull request, read with `gh pr list`: still open, closed, or none. An open pull request comes first, since its task is still going. Then git's answer: a worktree git finds in the default branch is under Merged even if its pull request was closed, and one GitHub can't answer for, because `gh` failed or its listing was cut off, stays under Not merged. The lookup sends GitHub the repository's name, runs after git's checks with its own time limit, is display only, and never decides what may go. The scan doesn't wait for it: the worktrees show with git's answer first, and move to their pull request's group together once GitHub has answered. Until then, 15 seconds at most, they can be seen but not ticked or cleaned. While the setting is off, the card offers it once, and the hint can be hidden. Worktrees with uncommitted work, a stash, a lock or a program using them aren't listed (#556), and neither are ones Purge can't check safely: those in iCloud or a synced folder, or in a repository with submodules or its own git filters or merge drivers
- **iOS Simulators**: every simulator that is shut down, one row each. A running simulator is listed so its space is counted, but it can't be selected
- **Simulator Runtimes**: one row per runtime that `simctl` reports as deletable
- **Xcode Components**: Xcode's optional Metal Toolchain (about 900 MB), removed with `xcodebuild -deleteComponent` when a full Xcode lists it as installed
- **Developer projects**: `node_modules`, Python virtual environments, Rust `target`, Flutter build output, Xcode `Pods`, Android `.gradle`, and other artifacts grouped by project

Simulators, runtimes and Xcode components are always Check First. They are deleted permanently, not moved to the Trash, and their section headers say so.

In **Settings → Cleaning**, choose **Projects count as stale after** (1 month to 2 years, or Show all) to control which projects appear. Age is measured from the last time anything in the project changed, including git activity, not from the date on `node_modules` or `target`. A project in use right now, with a terminal or dev server running inside it or a git command in progress, never appears.

Developer projects also come from the folders and drives you add under **Settings → Other folders to scan**. Projects found outside your home folder are always Check First, so Clean Safe Items and scheduled cleans never take them. A folder you add inside your home folder keeps the usual rules. Without Full Disk Access, only added folders inside your home folder are searched.

Git worktrees made by AI coding tools (Cursor, Codex, Conductor, T3 Code, Grok Build, and Claude Code) appear under **Orphaned Git Worktrees** only once their repository no longer lists them. A worktree Git still lists never appears there however old it is. It can be picked under **Git worktrees** instead, but only once everything in it is committed and kept by its branch or the default branch. One with uncommitted work, or with a terminal or agent working inside it, isn't listed there.

**Claude Code sessions** (#597) holds the past conversations Claude Code keeps in `~/.claude/projects`, one Check First row per project with its number of sessions and the day of the last one. The card has two parts. **Project folder is gone** lists projects whose folder is no longer on this Mac, removed worktrees included, once their sessions have rested for a day. A project on a drive or share that isn't connected doesn't count as gone. One you moved or renamed does, so check the name before you tick it. **Project not used lately** lists projects that are still here when neither their sessions nor the project itself, its files or git, were used for as long as "Projects count as stale after" says, with a floor of 30 days when that is set to Show all. Only the sessions go to the Trash: the project's `memory` folder and everything else in `~/.claude` stays. A project isn't listed, and doesn't move, while Claude Code or any other program is working in it. To find a project's folder Purge reads the folder names Claude Code wrote in the transcripts, on your Mac and nowhere else. Nothing rebuilds a conversation, so these rows are never ticked for you and never part of Clean Safe Items or a scheduled clean

## Large Files

Find space-hogging personal files without digging through folders:

- Scans **Documents**, **Desktop**, **Downloads**, **Movies**, **Music**, and **Pictures**, plus `~/Parallels`, `~/Virtual Machines.localized`, `~/VirtualBox VMs` and `~/.tart/vms` for virtual machines only, and iCloud Drive's own folder for files you can keep only in iCloud
- Also scans the folders and drives you add under **Settings → Other folders to scan**, on disks attached to your Mac only, never a network share or a cloud drive. A folder whose drive is unplugged is skipped and named, not shown as empty. Copies of a Mac or a home folder, Time Machine backups, app bundles and folders kept by Dropbox, Syncthing, Resilio Sync, ownCloud, Nextcloud or older OneDrive are never scanned there. Purge recognises those services by their marker files, so a folder another service syncs may still be scanned. Files there go to that drive's Trash
- A folder you moved and replaced with a link, such as `~/Documents` pointing to another drive, is scanned where the link leads when that is inside your home folder or on a drive under `/Volumes`, on a disk attached to your Mac. Its files are listed by their real path and go to that drive's Trash. A link anywhere else, such as into `~/Library/CloudStorage`, to a network share, or to a whole drive or a copy of a Mac, is not followed, and the scan says where it leads. Links inside the folders are never followed
- Skips managed libraries (Photos, iMovie, Music, and similar), hidden folders, and project folders like `node_modules`, `Pods`, `DerivedData` and build output. Deleting a single file out of a dependency tree only breaks the install, so those belong in Dev Tools, which removes them a folder at a time
- **Search** filters the list as you type, matching the file name, the folder it sits in, and its source label
- Filter by **size** (5 MB to 1 GB) and **last used** (any time up to over 1 year ago)
- Category chips for videos, audio, images, PDFs, archives, documents, AI models, virtual machines, and other files
- **Installers**: the `.dmg`, `.pkg`, `.mpkg`, `.iso` and `.xip` files in Downloads and on the Desktop, at any size. The chip has a size filter of its own, which starts at **Any size**. Installers under the main size filter show only here, not under All or in the Overview's figures. Nothing is ticked for you, and it is never part of Clean Safe Items or a scheduled clean
- **Duplicates**: a byte-for-byte scan finds identical copies, groups them together, and shows how much you'd reclaim by keeping one. A **Duplicates** chip gathers them in one place. **Delete extra copies** clears a whole tab of duplicates in one go. It suggests a copy to keep per set and marks the rest for Trash, and you can move the keeper to a different copy before anything is deleted. Each copy goes only while the one you keep is still there and unchanged since the scan. Nothing is removed until you review and confirm
- Sort by size, date, or name; select files and review before deleting
- **Quick Look** preview and **Show in Finder** from each row
- Deletions move files to **Trash**, so nothing is permanently erased unless you turn on **Offer to delete cleaned items permanently** in Settings and then choose **Delete Now…** on the finished screen
- **Keep Only in iCloud** frees the space an iCloud file takes on this Mac and keeps the file in iCloud, the same as Finder's Remove Download. The **iCloud** chip lists the synced files that also use space here, with how much you'd free, and the action sits there and in each synced file's right-click menu. The file stays in its folder in Finder with a cloud mark, and opening it downloads it again. Purge offers it only for files fully uploaded to iCloud, with no sync conflict, not set to Keep Downloaded, not hard-linked and unchanged for five minutes. It checks all of that again just before it acts on each file, and skips any file that is open in an app. Files in iCloud Drive's own folder are never offered for the Trash, since trashing them removes them from your other devices. It is never part of Clean Safe Items or a scheduled clean

Large Files is separate from cache cleanup: these are your personal files, not rebuildable caches.

## Restore images, virtual machines, and unfinished downloads

Some big files carry a label that says what they are. Hover it for the full explanation.

- **Restore image**: a macOS `.ipsw`, often 15 to 25 GB. It's only needed to set up a Mac, a device, or a virtual machine.
- **Virtual machine**: a Parallels (`.pvm`), UTM (`.utm`), or VMware Fusion (`.vmwarevm`) bundle. It's one row and goes to the Trash whole, never a disk file from inside it. If the app is still installed, the label says to remove the VM there, since the app keeps its own list. A VM whose app is open, or that holds a lock file, stays off the list until you quit the app.
- **VirtualBox and Tart VMs**: each VM is a folder, not a bundle. Purge lists a folder in `~/VirtualBox VMs`, or in a group folder there, that holds its own `<name>.vbox`, and a folder directly in `~/.tart/vms` that holds `config.json` and `disk.img`. Each is one row and goes to the Trash whole. A VirtualBox VM stays off the list while VirtualBox is open. Any of these VMs stays off the list while a process has a file open in its folder, or when Purge can't check that. A VirtualBox VM whose disk another VM still uses, such as a linked clone, stays off the list too. Tart's image cache in `~/.tart/cache` is never touched.
- **Unfinished download**: `.crdownload`, `.part`, and Parallels' `.prlupd-part` files, and Safari's `.download` bundle when it sits directly in Downloads.

## Local AI models

Downloaded models are often the largest files on a Mac and are easy to forget. They appear in Large Files under the **AI Models** category, one row per model, named the way you installed it, with the app or library that downloaded it as the location. Purge knows the stores of **Ollama**, **LM Studio**, the **Hugging Face Hub** cache (`~/.cache/huggingface/hub`; `HF_HOME` and `HF_HUB_CACHE` are honoured when they are set for apps, not only in a shell profile; Ollama's `OLLAMA_MODELS` is also read from `launchctl setenv`, the way Ollama's Mac app reads it), swift-transformers, apps that keep models under `~/Library/Caches/huggingface`, **PyTorch Hub**, **Whisper**, **GPT4All**, **Jan**, **DiffusionBee** and **Draw Things**. Chrome's on-device model, **Gemini Nano**, is one row per Chrome channel, offered only while that channel is closed. Turn off On-device AI in Chrome's settings first, or Chrome may download it again. Weight files over 100 MB in `~/Library/Caches`, `~/Library/Application Support` and `~/.cache` that belong to no known store are listed too, by the folder they sit in, so you can tell which app downloaded them.

Purge understands Ollama's content-addressed storage, so a model's size counts only the bytes that would actually be reclaimed rather than blobs shared with another model. A Hugging Face model is its whole cache folder, so a blob two snapshots share is counted once and never removed from under the other. Models always go to the Trash and are never part of Clean Safe Items or a scheduled clean. When an app keeps its own list of installed models that Purge can't update, the row says the app may still show the model as installed.

## App Uninstaller

Dragging an app to the Trash leaves most of it behind: caches, preferences, containers, saved state, logs, cookies and website data, and login helpers pile up on disk. The Uninstaller removes the app and those leftovers in one pass.

- Lists the apps you installed in **Applications** and **~/Applications**, in the **Applications** folder at the top of any drive you plug in, and in folders you add under Settings > Where Purge looks for apps (or from the hint under the app list), skipping system apps and Purge itself. Each tile shows what an uninstall would free: the app bundle plus the leftovers Purge matched to it
- Apps from one vendor that share a folder, such as the four apps in `/Applications/DaVinci Resolve`, show as one entry that opens to its apps
- Select one or more apps, then review a sheet with a section per app that lists every item with its path and size
- Matching is strict, so uninstalling one app can't sweep in files shared across a vendor's apps. Every match arrives checked, and you untick what you want to keep. Three kinds start unticked: a hidden folder in your home folder that holds the app's settings, an Application Scripts folder with scripts in it, and anything another installed app still uses, which is held back and marked "Kept, still used by" that app. When Purge can't read one of your app folders, an app there could be using any of them, so they all stay and Purge names the folder
- A running app is asked to quit first, and only gracefully. If it won't, it's left installed and the rest of the batch still goes through
- Everything confirmed moves to **Trash** through the same delete engine as the rest of Purge, so it can all come back. The one exception is an app Homebrew installed as a cask: the review sheet offers two buttons, Remove with Homebrew and Move All to Trash, and says that Homebrew deletes the app permanently and runs the cask's own uninstall steps, which can stop its background services and delete its helper tools and installer files permanently too. A cask that installs several apps is never offered to Homebrew. Its leftovers still go to the Trash, and if Homebrew refuses, the app goes to the Trash instead
- Optional, off by default: turn on **Review leftovers when an app is deleted** in Settings. A small background watcher then notices when an app leaves one of those folders — even if Purge is quit — opens Purge with just that app's leftovers, and gets out of the way after you confirm or dismiss. Nothing moves without that review. In this review only exact bundle-id and app-group matches inside your home folder arrive checked; looser name-only matches arrive unchecked for you to confirm
- Some apps are installed under an administrator, so your account can't move them to the Trash, and the same goes for their leftovers in `/Library`. Turn on **Remove admin-locked apps without a password** in Settings and a small helper that runs as root moves them to your Trash. It moves only paths the uninstaller approved, and leftover macOS update files. On a standard account the setting reads **Remove admin-locked apps**, and Purge asks for an administrator's name and password each time
- You can start from Finder too: turn on **Uninstall from Finder's right-click menu** in Settings, then right-click an app and choose **Uninstall with Purge**. Dropping an app on Purge's Dock icon does the same

The Uninstaller has two more lists beside **Installed Apps**. Each appears when its scan finds something:

- **Leftovers**: files left behind by apps that are already gone, grouped by how Purge matched them to the app. Nothing is selected for you
- **Command-Line Tools**: tools installed by a script go to the Trash: the tool's folder in your home folder, the commands in `~/.local/bin` that start it, and its background jobs. Tools installed by Homebrew, npm, pipx, uv or Cargo are removed by that manager's own uninstall, permanently. The confirmation lists the two groups separately

## Safety labels

Purge assigns a safety label to every item it recognizes:

| Label | Meaning |
|-------|---------|
| ✅ **Safe to Clean** | Known cache or rebuildable artifact, safe to remove |
| ⚠️ **Check First** | May be safe, but could cause inconvenience |

Filter with **All**, **Safe to Clean**, or **Check First** (⌥⌘1–⌥⌘3). Sort by size, date modified, or name.

Unidentified folders are left out of the list entirely. Purge only shows what it knows about.

The labels and explanations are there to be checked, not read cover to cover. Select the safe items and clean them, or open the reasoning behind any single row first. Either way is fine.

## Cleaning

- **Clean Selected**: pick specific rows, review in a confirmation sheet, then delete. Git and lockfile checks run before anything is removed
- **Build caches in use**: when an app or tool is using a build cache you picked, such as Xcode's build files, the confirmation sheet names it. For a normal app it offers **Quit**, the same request as choosing Quit in the app, never a force quit. A background tool is shown as the app that started it, so a server Claude runs reads as Claude. A tool with no app behind it, or one you started in a terminal, gets **Stop**, which asks the tool to end and warns that unsaved work may be lost. A cache in use stays where it is unless you choose **Clean Anyway**, and Purge looks once more right before each move. When Purge can't tell what is running, a clean you confirm goes ahead
- **Clean Safe Items**: on the Overview, moves every Safe to Clean item to the Trash after one confirmation
- **Clean Safe Files**: the same safe cleanup from the menu bar. The button with the same name on a scan notification leaves a build cache in use alone, like a scheduled clean, because it can start minutes later, when a scan ends
- **Scheduled cleaning**: in **Settings → Cleaning**, turn on **Clean automatically** and choose how often (weekly, monthly, every 3 months, or a **Custom** interval you set in days, weeks, or months). Purge sends a local reminder when a clean is due and runs it the next time you open or switch to Purge, so the cleanup keeps happening without you thinking about it. The first time, Purge lists every item it would move to the Trash, with its path and size, and moves nothing until you choose Move to Trash. Not Now closes the list, and it opens again an hour later the next time you switch to Purge. It leaves a build cache alone while a build tool is using it, such as Xcode's DerivedData while Xcode is open. It never cleans in the background
- Files and folders move to the **Trash**. Purge never empties the Trash. iOS simulators and simulator runtimes are deleted permanently through Xcode's `simctl`. The Metal Toolchain is deleted permanently through `xcodebuild -deleteComponent`, and Xcode downloads it again when a project needs it. Time Machine local snapshots are deleted permanently through `diskutil`; Purge keeps the newest, every one kept from a backup, and any that is in use or that macOS protects. The Apple Intelligence models are released through Apple's asset service and can be downloaded again. Tools and cask apps a package manager installed are removed by that manager's own uninstall, permanently, when you pick that in the review sheet
- After a clean of 1 GB or more, the finished screen says when **Time Machine snapshots** may still hold the space, with a button that shows their row on the Overview. After **Delete Now…**, or after deleting simulators, Purge says so on the finished screen and in Cleaning history when a snapshot keeps at least half of what was deleted. It asks macOS about the files themselves, so space that stays away for another reason isn't put on snapshots. A clean never removes a snapshot
- With **Offer to delete cleaned items permanently** turned on in Settings (it's off until you turn it on), the finished screen of a clean you start shows a **Delete Now…** button under Done, which deletes for good only what that clean moved to your Trash, once you confirm. A progress bar names the item being deleted and shows how much is done. It needs Full Disk Access. Scheduled cleans, the Clean Safe Junk shortcut, the menu bar, uninstalling an app and the review after an app is removed outside Purge never offer it. Cleaning Leftovers on the Uninstall page does, like any other clean you start in the window. Like Empty Trash, it deletes an item even when an app still has it open or it changed after the clean. An item you put back, one that is locked or protected, and items on other drives or in iCloud Drive's Trash stay. The screen lists each item it tried to delete that is still in the Trash, with the reason, and says so when some had already left the Trash, without naming those. A folder that Purge empties entry by entry is judged entry by entry, so its other entries can be deleted while a locked one stays. Cleaning history lists what was deleted this way as deleted permanently

## Settings

Settings is a tab in the sidebar (⌘,) with five groups:

- **General**: **Keep Purge in the menu bar**, which is off on a new install. When it is on, Purge keeps running after you close the window, and you can also choose **Launch Purge at login** and **Hide Dock icon**. **Scan when Purge opens**, which is on by default. **Appearance** is Auto, Light, or Dark
- **Cleaning**: **Clean automatically**, with a frequency and the next-clean date. **Projects count as stale after**, the threshold for Developer Projects. **Other folders to scan**, the folders and drives Large Files and Developer Projects scan besides your home folders. **Excluded folders**, the folders you've told Purge to leave alone, each with its current size. Right-click a row in App Caches, Dev Tools or Large Files and choose **Exclude from scans** to add one. An excluded simulator runtime is listed by name and build, with the size it had when you excluded it. Excluding only ever narrows what Purge looks at
- **Uninstalling**: **Uninstall from Finder's right-click menu**, **Where Purge looks for apps**, **Review leftovers when an app is deleted**, and **Remove admin-locked apps without a password**
- **Updates and History**: **Check for updates automatically**, **Install updates automatically**, and **Cleaning history**, which lists every automatic and manual clean with the space freed and the item count, and shows a summary of the last one. Open a clean to see what was moved to the Trash, what was deleted permanently, and what was skipped
- **Uninstall**: **Uninstall Purge**, covered under [Uninstalling](#uninstalling)

## More

- **First-run onboarding**: a welcome, a first scan, and the results with a button that moves the safe items to the Trash. Last comes an optional request for Full Disk Access, shown only if Purge doesn't have it
- **Menu bar companion**: recoverable space at a glance, quick open, and scan/clean actions. It is optional and off on a new install; turn on **Keep Purge in the menu bar** in Settings
- **Shortcuts and Spotlight**: three actions, Scan for Junk, Clean Safe Junk, and Uninstall an App. Clean Safe Junk leaves a build cache in use alone, like a scheduled clean, because an automation can run it while you are away
- **Languages**: the app is in English, Simplified Chinese, Russian, Turkish, Arabic, Brazilian Portuguese and Japanese, and follows your system language
- **Disk summary**: the Overview shows used and free space; the sidebar shows what is already in the Trash, and each scan tab's size
- **In-app updates**: the About screen checks for, downloads, and installs new versions
- **Year recap**: from 1 December to the end of January, a file named after the year (`2026.zip`) sits at the top of the sidebar, over a band of its pattern. It opens a short recap of what you cleared that year: the total, what kept coming back, the biggest single item, the apps you removed, and when you tend to clean, then a picture you can copy, save or post. It needs at least 10 cleans and 5 GB in the year, and shows only the screens your year can support. Afterwards each year's file stays in **Cleaning history**. Nothing opens by itself

## Keyboard shortcuts

| Shortcut | Action |
|----------|--------|
| ⌘R | Scan the current tab (Scan Everything on the Overview) |
| ⇧⌘R | Scan Everything, from any tab |
| ⌘1–⌘5 | Go to Overview, App Caches, Dev Tools, Large Files, or App Uninstaller |
| ⌥⌘1–⌥⌘3 | Filter by All, Safe to Clean, or Check First, on App Caches and Dev Tools |
| ⌘F | Search on Large Files and App Uninstaller |
| ⌘, | Open Settings |

## What goes to the Trash and what is removed for good

Files and folders go to the Trash by default, and Purge never empties the Trash, so you can put them back until you empty it yourself. Deleted permanently: iOS simulators and simulator runtimes, through Xcode's `simctl`; Xcode's optional Metal Toolchain, through `xcodebuild -deleteComponent` (Xcode downloads it again when a project needs it); Time Machine local snapshots, through `diskutil` (Purge keeps the newest, every one kept from a backup, and any that is in use or that macOS protects); the Apple Intelligence models on macOS 27, which Apple's asset service releases and Purge can download again; command-line tools and Homebrew cask apps that their package manager uninstalls, when you choose that in the review sheet. With **Offer to delete cleaned items permanently** turned on in Settings, the finished screen of a clean you start can delete for good only what that clean moved to your Trash, once you confirm. Scheduled cleans, the Clean Safe Junk shortcut, the menu bar, uninstalling an app and the review after an app is removed outside Purge never offer it. Cleaning Leftovers on the Uninstall page does, like any other clean you start in the window. Docker Desktop's folder goes to the Trash. Purge does not run `docker system prune`.

## Full Disk Access

Purge works without Full Disk Access: it scans App Caches and Dev Tools. With it, Purge also finds App Store apps' caches, large files, installed apps and deleted apps' leftovers.

1. At the end of the first run, or later from **Look deeper**, click **Let Purge in**. System Settings opens
2. Find Purge in the list and turn on its switch
3. Come back to Purge. It notices the change by itself. If macOS offers to reopen Purge, go ahead

Choose **Not now** to skip it. You can turn the access off anytime in System Settings.

## Updating

Purge updates itself in place. Once a day it checks for a new version, and when one is available the update window appears with the release notes. Choose **Install Update** and Purge downloads it, verifies its signature, installs it, and relaunches. You don't need to visit the release page or drag anything.

By default nothing is installed without your confirmation. You can also check whenever you like from the **About** screen, and if you'd rather Purge didn't check on its own, turn off **Check for updates automatically** in **Settings → Updates and History**.

If you'd rather not be asked, turn on **Install updates automatically** in the same place, or tick the matching box in the update window. New versions then download in the background and install the next time Purge quits. Once one is ready, **Restart to Update** in the Purge menu, the menu bar menu or the **About** screen installs it straight away. That helps if you keep Purge in the menu bar and rarely quit it.

Updates are delivered through [Sparkle](https://sparkle-project.org), the standard update framework for Mac apps outside the App Store. Each update is signed with a key that lives only on the developer's machine, and Purge refuses any download that doesn't carry a matching signature.

### Updating with Homebrew

If you installed through Homebrew, you can update from the terminal instead:

```bash
brew upgrade --cask purge
```

Either route is fine. Your settings, cleaning schedule, and history are kept whichever way you update; they live separately from the app. You won't need to grant Full Disk Access again either, since the permission stays with Purge.

You can also browse past versions on the [releases page](https://github.com/jithin-sabu/purge-app/releases) anytime.

## Uninstalling

Choose **Uninstall Purge…** in the Purge menu, or **Settings → Uninstall → Uninstall…**. Purge lists what it runs in the background on your Mac (the deleted-app watcher, the admin helper, the Finder right-click item, the cleanup reminder and launch at login), turns each one off and checks it really stopped, then moves itself to the Trash and quits. If **Skip build folders in Time Machine** is on or marked any folders, Purge turns it off and takes its marks away first, so those folders go back into your backups. If a mark can't be taken away, Purge stops and says so before anything moves; choosing **Uninstall Anyway** then leaves that folder out of backups. One rare mark stays without a warning: if Purge marked a folder but couldn't save its record of doing so, it can't tell that mark from one you or another app set, so it leaves it. To check a folder yourself, run `tmutil isexcluded` on it.

Your settings and cleaning history stay on your Mac, so a reinstall picks up where you left off. Tick **Also move settings and history to the Trash** to move them too. Nothing is deleted permanently; you empty the Trash when you're ready.

macOS doesn't let an app remove its own Full Disk Access. If Purge had it, the last screen offers **Quit and Open Full Disk Access**. In System Settings, select Purge and click the minus button.

Already dragged Purge to the Trash? Download it again, open it, and choose **Uninstall Purge…**, so nothing it ran keeps running. To check nothing is left, Purge should be gone from **System Settings → General → Login Items & Extensions**, and this should print nothing:

```bash
pgrep -fl io.getpurge
```

## Privacy

Purge runs entirely on your Mac. Your excluded folders, cleaning history and last scan stay in its Application Support folder, and your settings in its preferences. Nothing is uploaded. The last scan is saved so Purge has something to show while it scans again. Nothing from Desktop, Documents, Downloads or iCloud is written to it, and Large Files keeps only its totals, by kind of file, never a file name.

Purge goes online only for updates: the daily update check, and update downloads, whether you install an update yourself or let Purge install it automatically. Once a day the check fetches a small XML file (the appcast) from updates.purgemac.com, a small server that passes on the file from this repo. That server counts checks and downloads in aggregate, as daily totals by Purge version, and stores no IP address or anything else that identifies you. Update downloads still come from GitHub releases. If the server is down, the next check gets the file straight from GitHub. Apart from the Purge version, the check sends nothing about you or your Mac, and you can turn it off in **Settings → Updates and History**.

Purge reads some file contents, on your Mac only. To find duplicates it compares files of the same size byte for byte. To work out which app or tool a file belongs to, it reads small files such as an app's `Info.plist`, LaunchAgent plists, and the scripts that start command-line tools. It never sends file contents anywhere.

The year recap is worked out on your Mac from your cleaning history, and nothing in it is uploaded. The picture it makes shows your total and a pattern, and no name of an app or a file. A second picture, which you pick yourself, adds the names and sizes of up to five of the biggest things you cleared. It never names a file of your own, and nothing from Large Files. **Share on X** copies that picture and opens X's compose page in your browser with a line of text. Purge sends nothing itself, and you paste the picture in.

Purge does not use AI. Nothing you scan or clean is sent to an AI service.

## Requirements

- macOS 13.0 or later
- Full Disk Access (optional; Large Files, the App Uninstaller and leftovers need it)
- Xcode (optional, for iOS simulators and simulator runtimes). If you deleted Xcode, Purge still finds the simulators it left behind
