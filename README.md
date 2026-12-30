<div align="center">

<img src="docs/images/logo.png" width="112" alt="Sweep icon">

# Sweep

**A disk cleaner for the macOS menu bar. See how much space caches, installers and WeChat files take up, tick what to remove, and clean.**

[![Release](https://img.shields.io/github/v/release/winbeau/sweep?color=0A7CFF&label=release)](https://github.com/winbeau/sweep/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/winbeau/sweep/ci.yml?branch=main&label=CI)](https://github.com/winbeau/sweep/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#install)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/github/license/winbeau/sweep?color=96698A)](LICENSE)

**[Live demo](https://winbeau.github.io/sweep/)** · English · [简体中文](README.zh-CN.md)

<img src="docs/images/demo.gif" width="420" alt="Demo: tick items, clean, confirm, then choose WeChat files by type">

<sub>The demo uses made-up data (<code>SWEEP_DEMO=1</code>). The app is in Chinese and English.</sub>

</div>

## Install

Download **Sweep-&lt;version&gt;.dmg** from the [latest release](https://github.com/winbeau/sweep/releases/latest), open it, and drag **Sweep** into **Applications**.

The app is ad-hoc signed and not notarized by Apple, so macOS blocks the first launch. Run this once:

```bash
xattr -dr com.apple.quarantine /Applications/Sweep.app
```

Or try to open it once, then click **Open Anyway** in **System Settings › Privacy & Security**.

To see WeChat and the Trash, also turn Sweep on in **System Settings › Privacy & Security › Full Disk Access**. It works without it, minus those two.

Right-click the menu bar icon to open settings or switch between Chinese and English.

Requires macOS 14 or later, on Apple silicon or Intel. The Liquid Glass interface needs macOS 26; earlier versions get a frosted panel.

<table>
<tr>
<td><img src="docs/images/clean-light.webp" alt="Clean tab"></td>
<td><img src="docs/images/wechat-light.webp" alt="WeChat tab"></td>
<td><img src="docs/images/files-dark.webp" alt="Files tab in dark mode"></td>
</tr>
</table>

## Usage

Click the broom in the menu bar. Items are in five groups:

| Group | What's in it | Default |
|---|---|---|
| **缓存** · Caches | Caches from uv, npm, pip, Homebrew, Cargo, Go, Gradle, Xcode, SwiftPM, pnpm, Electron, Chrome and Lark, build output of Rust and Swift projects, leftover app updates | Ticked; rebuilt when needed. Anything being built or used is locked |
| **删除后要重新下载** · Needs a re-download | `node_modules`, Python virtual environments, Playwright browsers, Android system images, simulator runtimes Xcode isn't using | Unticked |
| **删除后无法恢复** · Not recoverable | Trash, installers in Downloads, colima, Android emulators | Unticked; installers are listed one by one |
| **反复增长的缓存** · Keeps growing | Caches you have already cleaned three or more times | Unticked; shows how many days they take to reach full size again |
| **其他占用** · Other | WeChat files, `~/Papers`, installed apps, app data and hidden folders over 1 GB, anything in a protected location | Display only; WeChat and Papers open a file list |

Sweep asks for confirmation first. Files are **deleted permanently and skip the Trash**.

- **Shortcuts:** ⌘R rescan, ⌘, settings, ⌘1 / ⌘2 / ⌘3 / ⌘4 switch tabs, Esc back or close, ⌘Q quit.
- **Daily scan:** 5 a.m. by default, read-only, and you can change the time.
- **Whitelist:** paths it must never touch go in `~/Library/Application Support/Sweep/whitelist.txt`, one per line.

### WeChat

Choose what to clean by type:

| Type | Default | Notes |
|---|---|---|
| Caches and temporary files, thumbnails, HD copies | Ticked | Thumbnails only if the original is still there |
| Mini programs and web pages, migration leftovers | Unticked | |
| Images, videos, files, attachments in forwarded chats, Moments, stickers | Unticked | Can be limited to older than 1, 3, 6 or 12 months |
| Chat history and account data | Not selectable | |

When you clean images or videos, their thumbnails are kept. Anything changed in the last 24 hours or shared through a hard link is skipped. Sweep doesn't decrypt the databases and needs no key.

Files first move to a quarantine folder, and you can put them back. Quarantine is on the same disk as WeChat, so space is freed only when you delete from quarantine. Files are deleted automatically after 30 days; change that to 7 days, 90 days or never in settings, or restore and delete by hand on the WeChat tab at any time.

You can click 清理 (Clean) while WeChat is open: Sweep asks first, quits WeChat if you allow it, then starts cleaning.

Click the arrow next to a type to see the actual files, open them, and tick them one by one.

### Files

Lists office documents (PDF, Word, PowerPoint, Excel, iWork, WPS, OpenDocument) in Documents, Desktop, Downloads, `~/Papers` and WeChat, and finds identical copies.

- **Duplicates are matched by content**, not by name. The copy to keep is chosen in this order: your own folders, Downloads, WeChat.
- **Every file gets a suggestion**: delete, may delete or keep, with a reason such as duplicate, older version, installer or worth keeping.
- **Nothing is ticked for you.** Click 选中 to tick the files suggested for deletion.
- **Lists update right after cleaning.** Moved files disappear from every list at once, and the sizes follow.
- **Everything can be recovered.** WeChat files go to quarantine, other files go to the Trash.
- Code and paper projects (with `.git`, `package.json`, `.tex` and so on) are left out. Files that exist only in iCloud are never downloaded.

### Disks

A Drive tab appears when an external drive is connected or something has been moved to one.

<img src="docs/images/disks-choose-light.webp" width="320" alt="Move to Drive page: each folder has a suggestion and a reason">

- **View and eject.** Shows each volume's format, used and free space. If a program is using the drive, Sweep names it and doesn't force the eject.
- **Move to the drive.** Finds large folders and gives a suggestion and a reason for each. Suggested ones are ticked; after one confirmation they move one by one, and anything that can't move is skipped with the reason. Content goes into `Mac/` on the drive and a symlink stays behind, so the old path still works.
- **Move back.** Everything you've moved is listed here. Tick it to put it back. Items on a disconnected drive are marked.
- **Split folders.** Folders that can't move as a whole (`~/.claude`, Documents, app data) are broken into subfolders and judged one by one. Caches get their own section.
- **Keep on Mac.** Tick folders in settings; they are never moved.
- **Automatic.** Turn it on in settings and Sweep moves its suggestions after each background scan. If an app replaces a link with a new folder, it is moved again and the older copy goes to `Mac-旧版本/` on the drive. Possible contracts and IDs, and anything uncertain, are never moved automatically.
- **Only what changed is measured again.** Folder sizes and suggestions are kept in a local database, so the list opens right away and only changed folders are measured again. Folders under 512 MB aren't listed.
- **Force quit.** If an app is using a folder, Sweep can quit it, move the folder and open the app again. It asks first, because unsaved work is lost.
- **Links live in a database:** `~/Library/Application Support/Sweep/links.sqlite`, with a log of every move.
- **Format.** APFS (Mac only) or ExFAT (also readable on Windows and Android, but can't hold moved content). You have to type the current volume name first, and a drive that holds moved content can't be formatted.

These stay on the Mac by default: anything written in the last few days, build output, `node_modules`, command-line tools, uv and pnpm stores, app data that contains an updater, folders that may hold contracts or IDs, and the folders you list in settings. Sandboxed app data, keys and system folders can't be moved.

After a move, the drive holds the only copy, and Time Machine doesn't back up external drives by default.

### Model (optional)

Suggestions work without one. Press ⌘, and enter an endpoint and key, then click Save. Sweep fetches the model list; pick one or type a name. Suggestions are then based on file names too. Any OpenAI-compatible endpoint works, including local Ollama and LM Studio.

Sweep asks before it sends any file names. If you agree, it sends file names, sizes, dates and the general location (Documents, Downloads, WeChat and so on), plus the names and sizes of cleanup items. When you choose what to move to a drive, it also sends each suggested folder's name, size, date, type and a few file names from it; the model can only turn a suggestion to move into one to keep. It never sends file contents or full paths. The model can only suggest; it can't touch files.

Settings are stored in `~/.config/sweep/ai.json`, readable only by you.

### Command line

Every release also includes the `sweep` command:

```bash
sweep scan                    # read-only; --json for JSON, --fast to re-measure only what changed
sweep clean                   # preview caches; --yes deletes, --trash moves to the Trash instead
sweep clean --tier oneTime    # preview the not-recoverable group; also needs --yes
sweep history                 # how often things were cleared and how fast they return
sweep insights                # suggestions for this Mac
sweep wechat                  # WeChat usage; --restore <batch> puts one batch back
sweep index                   # changes between scans; --record saves one now
sweep files                   # office documents and duplicates; --duplicates lists every group
sweep advise --ask            # ask the model; --models lists models, --model <name> switches
sweep move                    # preview what should go to the external drive; --yes moves it, --all also lists what stays and why. Safe to rerun
sweep moved                   # what is on external drives; claim <paths…> records links you made by hand
sweep loginitem install       # launch at login; uninstall to stop
sweep whitelist               # show the whitelist
```

## Safety

- **Only registered locations.** There is no "anything not blacklisted" rule. A path must be one of the directories in [`Targets.swift`](Sources/SweepCore/Model/Targets.swift).
- **Protected folders are refused outright,** subfolders included: Documents, Desktop, Pictures, Mail, Keychains, `Library/Application Support` and more. The one exception is the downloadable part of Claude's virtual machine; session data is kept. Files in Documents and Desktop only move to the Trash when you tick them in the Files tab.
- **Duplicates are checked again before moving.** If the copy to keep is gone or has changed, the others stay put.
- **No symlinks, no other volumes.** A link to your NAS is never followed.
- **Checked again right before deleting.** If a folder was swapped or an app reopened since the scan, it stops.
- **Moves are verified before the original is deleted.** Every file is read back from the drive and compared, and only then replaced with a link. If you cancel, unplug or crash midway, the original is still there and Sweep tidies up at the next launch.
- **Only external physical drives can be formatted.** Internal disks, the startup disk and disk images are refused, and Sweep checks again that it is the drive you confirmed.
- **No `sudo`.** Only your home folder and the external drive you choose.
- **Every cleanup is logged** in `~/Library/Application Support/Sweep/history.jsonl`.

## Performance

Measured on an Apple silicon Mac with 6 performance cores, scanning about 1 million files:

| | v0.1 (ran `du`) | Now |
|---|---:|---:|
| Full scan | 15.4 s | 3.3–4.7 s |
| Scan again, nothing changed | 15.4 s | about 0.05 s |
| CPU used in 20 s idle | — | not measurable (0.00 s) |
| Memory footprint | — | 16 MB |

How:

- `getattrlistbulk` returns sizes for a batch of files per system call, and six threads share one directory queue so a single big folder can't hold up the rest. Results match `du` to the byte, and a test checks that.
- When you reopen the panel, Sweep asks the system's file event log which folders changed and reuses the last size for the others. Manual and daily scans always measure everything.
- After cleaning, Sweep subtracts the moved files from the lists and sizes first, then measures only the folders it touched in the background and updates the local index.
- The last result is stored locally, so the panel opens with content while the scan runs in the background. There is no polling and no idle animation.

## Build from source

Requires Xcode 26 or later.

```bash
git clone https://github.com/winbeau/sweep.git
cd sweep
swift build && swift test
./scripts/install.sh                 # build and install to /Applications; --login to launch at login
VERSION=0.3.3 ./scripts/release.sh   # dist/*.dmg, *.zip and SHA256SUMS
```

## Project layout

```
Sources/
  SweepCore/        the engine, no UI
    Model/          target registry and data types
    Scan/           parallel walker, change detection, scanner
    Clean/          safety checks and deletion
    WeChat/         WeChat classification and quarantine
    Storage/        cleanup log, snapshots, insights, schedule
    AI/             OpenAI-compatible calls and read-only tools
    Files/          File lists, duplicates, per-file suggestions
    Disks/          External drives: view, move, eject, format
  SweepApp/         the menu bar app (App/ Model/ Views/ Resources/)
  SweepCLI/         the sweep command
Tests/              unit tests; deletion tests run for real in a temporary home folder
scripts/            build, install, release, screenshots
site/               the demo site, deployed on push to main
docs/               design notes and images
tools/              standalone helpers
```

Design notes are in [docs/design.md](docs/design.md) (Chinese).

## Acknowledgements

- WeChat classification and skip rules follow [wxkit](https://github.com/liusheng22/wxkit) (MIT).
- The safety model borrows ideas from [Dusty](https://github.com/yagcioglutoprak/dusty) and [Mole](https://github.com/tw93/Mole); no code was copied from either.

## License

[MIT](LICENSE)
