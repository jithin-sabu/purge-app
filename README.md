<div align="center">

  <img src="Assets/purge-iOS-Default-1024x1024@1x.png" width="128" alt="Purge app icon" />

  <h1>Purge</h1>

  <p><b>Free up your Mac. Safely.</b></p>

  <p>English | <a href="README.zh-CN.md">简体中文</a> | <a href="README.ru.md">Русский</a> | <a href="README.uk.md">Українська</a> | <a href="README.ar.md">العربية</a> | <a href="README.tr.md">Türkçe</a> | <a href="README.pt-BR.md">Português (Brasil)</a></p>

  <p>
    A free, open-source native Mac app that clears the cache and junk your Mac piles up on its own.<br/>
    Files go to the Trash by default, so you can put them back.
  </p>

<p>
  <a href="https://purgemac.com"><img src="https://img.shields.io/badge/website-purgemac.com-blueviolet?logo=data:image/svg%2bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJ3aGl0ZSIgc3Ryb2tlLXdpZHRoPSIyIiBzdHJva2UtbGluZWNhcD0icm91bmQiIHN0cm9rZS1saW5lam9pbj0icm91bmQiPjxjaXJjbGUgY3g9IjEyIiBjeT0iMTIiIHI9IjEwIi8+PHBhdGggZD0iTTIgMTJoMjAiLz48cGF0aCBkPSJNMTIgMmExNS4zIDE1LjMgMCAwIDEgNCAxMCAxNS4zIDE1LjMgMCAwIDEtNCAxMCAxNS4zIDE1LjMgMCAwIDEtNC0xMCAxNS4zIDE1LjMgMCAwIDEgNC0xMHoiLz48L3N2Zz4K" alt="Website" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jithin-sabu/purge-app/build.yml?branch=main&label=build" alt="Build status" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jithin-sabu/purge-app?color=blue" alt="License: MIT" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><img src="https://img.shields.io/github/v/release/jithin-sabu/purge-app?label=latest&color=red" alt="Latest release" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases"><img src="https://img.shields.io/github/downloads/jithin-sabu/purge-app/total?label=downloads&color=orange" alt="Total downloads" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/stargazers"><img src="https://img.shields.io/github/stars/jithin-sabu/purge-app?color=yellow" alt="GitHub stars" /></a>
</p>

<p>
  <a href="https://trendshift.io/repositories/64435" target="_blank"><picture><source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/64435?theme=dark"><img src="https://trendshift.io/api/badge/repositories/64435?theme=light" alt="jithin-sabu/purge-app | Trendshift" width="250" height="55"/></picture></a>
</p>

  <p>
    <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><b>Download</b></a>
    &nbsp;·&nbsp;
    <a href="#installation">Install guide</a>
    &nbsp;·&nbsp;
    <a href="#build-from-source">Build from source</a>
    &nbsp;·&nbsp;
    <a href="#security">Security</a>
  </p>

  <img src="Assets/github-hero.png" width="720" alt="Purge scanning a Mac for safe-to-clean cache" />

</div>

---

Your Mac fills up with files you never asked for: app caches, logs, old installers, build folders, simulators, forgotten downloads and the leftovers of apps you deleted long ago. Purge finds them and tells you in plain language what each one is and whether it's safe to remove. Then it clears the safe ones in one click.

Files go to the Trash, and Purge never empties it, so you can put them back. A few things are deleted permanently, and [What goes to the Trash](#what-goes-to-the-trash) lists them.

## Installation

Purge needs macOS 13 or later.

**With Homebrew**

```bash
brew install --cask purge
```

**Or download it**

1. Download the `.dmg` from the [latest release](https://github.com/jithin-sabu/purge-app/releases/latest).
2. Open it and drag Purge to Applications.
3. Open Purge. It is notarized by Apple, so it opens with no extra steps.

<details>
<summary>Check your download (optional)</summary>

Every release since v1.4.0 has a `.dmg.sha256` file. Download it into the same folder as the `.dmg`, then run the check in that folder. This example uses Downloads:

```bash
cd ~/Downloads
shasum -a 256 -c Purgev*.dmg.sha256
```

A result ending in `OK` means the file is exactly the one that was published.

</details>

**Full Disk Access is optional.** Without it, Purge scans App Caches and Dev Tools. With it, Purge also finds App Store apps' caches, large files, installed apps and leftovers from deleted apps. Purge asks at the end of the first run. To grant it later, click **Look deeper**, then **Let Purge in**, and turn on Purge's switch in System Settings. You can turn it off again anytime.

## Features

### Overview

- One bar for the whole disk. Used, free and total come straight from the volume, so they match System Settings.
- A row for each category with its size and share of the disk: App Caches, Dev Tools, Large Files, installed apps and leftovers from deleted apps. Click a row to open its tab.
- **Everything else** opens a read-only map of the rest of the disk: your own files, space you free in another app (Photos, Mail, the Trash), and what macOS manages.
- **Clean Safe Items** moves every Safe to Clean item to the Trash after one confirmation.
- **Hidden in System Data** shows Time Machine local snapshots and, on macOS 27, the Apple Intelligence models, which macOS gives you no switch to remove.

### App Caches

- Per-app cache folders in `~/Library/Caches` and in sandboxed apps' containers, each with the app's name, icon and a short explanation.
- System junk: app logs, crash reports, old macOS installers and leftover macOS update files.
- Video editors: the media cache Premiere Pro and After Effects share, DaVinci Resolve's render cache, and VN projects. Each project is its own Check First row, with the clips VN copied into it. Purge moves one only while VN is closed.
- When one app keeps caches in several places, they show as one row.

### Dev Tools

- Caches from Xcode (Derived Data, Archives, Device Support), Homebrew, npm, pnpm, Yarn, CocoaPods, Gradle, Flutter, Docker Desktop, VS Code, Cursor, JetBrains, Cargo, Terraform and more.
- Xcode build folders that `xcodebuild -derivedDataPath` put outside Derived Data. Each one is Check First and names the project it was built from.
- Git worktrees: linked worktrees with nothing uncommitted, whose commits are already in the default branch or stay on their branch. Each is Check First, with the Xcode build folders built from it, grouped by whether it's merged. Turn on Show pull requests from GitHub in Settings (off by default) to see which pull requests were closed or are still open, read with the GitHub CLI. The worktree and Git's entry for it go to the Trash together, and the branch stays. Ignored files in it, such as .env, go too. Worktrees with uncommitted work, a stash, a lock or a program using them aren't listed. Neither are ones Purge can't check safely: those in iCloud or other synced folders, or in a repository with submodules or its own git filters or merge drivers.
- iOS simulators, simulator runtimes, and Xcode's optional Metal Toolchain.
- Build folders in projects you no longer work on: `node_modules`, Python virtual environments, Rust `target`, Flutter build output, `Pods` and more, grouped by project. You choose how old a project must be, from 1 month to 2 years. Age counts from the last change anywhere in the project, git activity included, and a project with a terminal or dev server running in it never shows. A project you still work on shows only its build folders over 100 MB, such as Rust `target`, `.turbo` and `.next`, as Check First.
- The build folder Cargo shares across Rust projects, when you set one with `CARGO_TARGET_DIR`, `CARGO_BUILD_TARGET_DIR` (read when `CARGO_TARGET_DIR` is unset) or `build.target-dir`. It is Check First, because every project that uses it rebuilds from scratch. Purge reads the setting from its own environment, launchd and Cargo's own config file in `$CARGO_HOME` (`~/.cargo` by default), not from a shell profile or a project's `.cargo/config.toml`. The two variables need an absolute path: a relative one, such as `../cargo-target`, shows no row.
- Git worktrees that AI coding tools left behind, once their repository no longer lists them.
- Claude Code sessions: past conversations of projects whose folder is gone, or that you haven't used for as long as "Projects count as stale after" says. Each project is its own Check First row. Only the sessions go to the Trash. The project's memory notes stay.

<p align="center">
  <img src="Assets/readme/dev-tools.png" width="600" alt="Dev Tools listing caches with Safe to Clean and Check First labels" />
</p>

### Large Files

- Big files in Documents, Desktop, Downloads, Movies, Music and Pictures, and in any folders or drives you add.
- Filter by size and by when you last used a file, or by kind: videos, images, archives, documents, virtual machines and more.
- Virtual machines from Parallels, UTM, VMware Fusion, VirtualBox and Tart, one row per VM. A VM that is in use stays off the list.
- **Installers** lists the disk images and packages left in Downloads and on the Desktop, at any size.
- **Duplicates** finds byte-for-byte copies and suggests which one to keep.
- **AI Models** lists local models one row per model, from Ollama, LM Studio, the Hugging Face cache, Whisper, GPT4All, Jan, Draw Things and others. For Ollama, the size counts only what deleting the model would free.
- **Keep Only in iCloud** frees the space an iCloud file takes on this Mac and keeps it in iCloud, the same as Finder's Remove Download.
- Quick Look and Show in Finder from every row.
- Photos, Music and other app libraries are left alone.

<p align="center">
  <img src="Assets/readme/large-files.png" width="600" alt="Large Files listing AI models, big downloads and a duplicate copy" />
</p>

### App Uninstaller

- Removes an app together with its caches, preferences, containers, saved state, logs and login helpers. Drag an app to the Trash yourself and all of that stays behind.
- A review sheet lists every item with its path and size before anything moves. Matching is strict, and anything another installed app still uses is kept back and marked.
- Purge asks a running app to quit and never force-quits it. If the app won't quit, it stays installed.
- **Leftovers** finds files from apps you already deleted. **Command-Line Tools** removes tools installed by a script, or through Homebrew, npm, pnpm, pipx, uv or Cargo, or with `go install`.
- Optional: review an app's leftovers as soon as you delete it, or right-click an app in Finder and choose **Uninstall with Purge**.

<p align="center">
  <img src="Assets/readme/uninstaller.png" width="600" alt="App Uninstaller review sheet listing VLC and its leftovers" />
</p>

### Cleaning on a schedule

- Turn on **Clean automatically** in **Settings → Cleaning** and choose weekly, monthly, every 3 months or your own interval.
- Scheduled cleans take only Safe to Clean items, and move them to the Trash. The first time, Purge lists everything it would move and waits for you.
- Purge reminds you when a clean is due and runs it the next time you open Purge. It never cleans in the background.
- **Cleaning history** in **Settings → Updates and History** shows every clean, what it moved and how much space it freed.

### Everywhere else

- **Menu bar**: an optional icon that shows how much space you can free and runs a safe clean.
- **Shortcuts and Spotlight**: Scan for Junk, Clean Safe Junk and Uninstall an App.
- **Languages**: English, Simplified Chinese, Russian, Turkish, Arabic, Brazilian Portuguese and Japanese. Purge follows your system language.

Every feature and setting is described in [Purge in detail](docs/features.md).

## Safety labels

Every item Purge shows has a label and a plain-language explanation.

| Label | Meaning |
| --- | --- |
| **Safe to Clean** | Only data its app rebuilds by itself, such as a cache or a build folder. |
| **Check First** | Probably fine to remove, but it could cost you something: a slow rebuild, a download, or a setting. Read the explanation first. |

Clean Safe Items and scheduled cleans take only Safe to Clean items. Folders Purge doesn't recognise are not shown at all.

## What goes to the Trash

Files and folders go to the Trash, and Purge never empties it. A few things can't go to the Trash, so Purge deletes them permanently. It says so wherever you pick them, and never marks them Safe to Clean:

- iOS simulators and simulator runtimes, through Xcode's `simctl`
- Xcode's Metal Toolchain, which Xcode downloads again when a project needs it
- Time Machine local snapshots. Purge keeps the newest one, every one kept from a backup, and any that is in use or that macOS protects
- The Apple Intelligence models on macOS 27, which Purge can download again
- Command-line tools and Homebrew apps, when you choose to remove them with their package manager

If you turn on **Offer to delete cleaned items permanently** in Settings, the finished screen of a clean you start offers **Delete Now…** under the Done button. It's off until you turn it on. Once you confirm, it deletes only what that clean moved to the Trash and leaves everything else there alone. A folder is deleted with whatever is inside it by then. It needs Full Disk Access.

Docker Desktop's folder goes to the Trash. Purge doesn't run `docker system prune`.

## Security

Purge deletes files, so safety comes first.

- **Trash by default**: Apart from the short list above, everything Purge removes goes to the Trash.
- **Allowlist only**: Purge cleans only places on its safety allowlist and never touches what it doesn't recognise. The [safety page](https://purgemac.com/safety/) lists every one.
- **Checked again at delete time**: Right before anything moves, Purge checks each path against its safety rules again, and runs git and lockfile checks on project folders.
- **Root helper off by default**: A small helper that runs as root, for apps an administrator installed, stays off until you turn it on. Its source is in `PurgeHelper/`.
- **Open source and signed**: All the deletion logic is in this repo. The app is notarized by Apple, and Purge refuses any update that isn't signed by the developer's key.

Found a path Purge could delete when it shouldn't? Report it privately through [SECURITY.md](SECURITY.md).

## Privacy

- Purge runs entirely on your Mac. Nothing you scan or clean is uploaded.
- Purge doesn't use AI.
- Purge goes online only for updates. It checks once a day, and downloads an update when you install one, or in the background if you turned on automatic installs. The check sends the Purge version and nothing about you or your Mac, and you can turn it off in **Settings → Updates and History**.

[More about privacy](docs/features.md#privacy).

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘R | Scan the current tab |
| ⇧⌘R | Scan Everything |
| ⌘1 to ⌘5 | Go to Overview, App Caches, Dev Tools, Large Files or App Uninstaller |
| ⌥⌘1 to ⌥⌘3 | Show All, Safe to Clean or Check First |
| ⌘F | Search in Large Files and App Uninstaller |
| ⌘, | Open Settings |

## FAQ

**Can I undo a clean?**
Yes, for anything that went to the Trash. Use Put Back in Finder until you empty the Trash. **Settings → Updates and History → Cleaning history** shows what went where. Items deleted permanently can't be put back, though Xcode and Purge can download some of them again.

**Will cleaning break my apps?**
Safe to Clean items are data an app rebuilds by itself. An app may be a little slower the first time it starts afterwards while it rebuilds its cache. Check First items say what you might lose.

**Why doesn't Purge clean everything it finds?**
Purge cleans only what it knows is safe. A folder it doesn't recognise could hold settings, keys or your own work, so Purge leaves it alone.

**Does Purge need Full Disk Access?**
No. Without it you get App Caches and Dev Tools. With it you also get Large Files, the App Uninstaller and leftovers.

**How do I update Purge?**
Purge checks once a day and shows the release notes before it installs anything. You can let it install updates on its own, or turn the checks off, in **Settings → Updates and History**. With Homebrew, run `brew upgrade --cask purge`. Your settings, schedule and history are kept either way. [More about updating](docs/features.md#updating).

**How do I uninstall Purge?**
Choose **Uninstall Purge…** in the Purge menu. Purge turns off everything it runs in the background, then moves itself to the Trash. Your settings and history stay unless you tick the box to trash them too. [More about uninstalling](docs/features.md#uninstalling).

## Requirements

- macOS 13 or later, on Apple silicon or Intel
- Full Disk Access, optional, for Large Files, the App Uninstaller and leftovers
- Xcode, optional, for iOS simulators and simulator runtimes. If you deleted Xcode, Purge still finds the simulators it left behind

## Build from source

You need Xcode 26 or later, which needs macOS 15.6 or later. The app you build runs on macOS 13 or later.

```bash
git clone https://github.com/jithin-sabu/purge-app.git
cd purge-app
open purge.xcodeproj
```

Select the **purge** scheme and press **⌘R**. In **Signing & Capabilities**, choose your own team or **Sign to Run Locally**. [CONTRIBUTING.md](CONTRIBUTING.md#building-and-testing) covers command-line builds and tests.

## Contributing

Bug reports, safety findings and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Changes to what Purge can delete get extra review, and that is deliberate.

## License

MIT. See [LICENSE](LICENSE).

## Support

Purge is free. If it saved you some space, you can chip in from the **About** screen in the app or at [Buy Me a Coffee](https://buymeacoffee.com/jithinsabu).

<div align="center">

<a href="https://buymeacoffee.com/jithinsabu"><img src="https://img.shields.io/badge/support-Buy_me_a_coffee-FFDD00?style=flat&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee" /></a>

</div>

---

<div align="center">

**Jithin Sabu**

<a href="https://jithinsabu.com"><img src="https://img.shields.io/badge/jithinsabu.com-black?style=flat&logo=safari&logoColor=white" alt="Website" /></a>
<a href="https://linkedin.com/in/jithinsabu"><img src="https://img.shields.io/badge/LinkedIn-0A66C2?style=flat&logo=linkedin&logoColor=white" alt="LinkedIn" /></a>
<a href="https://x.com/sabu_jithin"><img src="https://img.shields.io/badge/X-000000?style=flat&logo=x&logoColor=white" alt="X" /></a>
<a href="mailto:jithin@purgemac.com"><img src="https://img.shields.io/badge/Email-EA4335?style=flat&logo=gmail&logoColor=white" alt="Email" /></a>

</div>