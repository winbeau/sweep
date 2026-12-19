<div align="center">

<img src="docs/images/logo.png" width="112" alt="Sweep icon">

# Sweep

**A disk cleaner that lives in your Mac's menu bar. What's safe to clear is already ticked, and it tells you what will just grow back.**

[![Release](https://img.shields.io/github/v/release/winbeau/sweep?color=0A7CFF&label=release)](https://github.com/winbeau/sweep/releases/latest)
[![CI](https://img.shields.io/github/actions/workflow/status/winbeau/sweep/ci.yml?branch=main&label=CI)](https://github.com/winbeau/sweep/actions/workflows/ci.yml)
[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#install)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/github/license/winbeau/sweep?color=96698A)](LICENSE)

**[Live demo](https://winbeau.github.io/sweep/)** · English · [简体中文](README.zh-CN.md)

<img src="docs/images/demo.gif" width="420" alt="Demo: untick an item, clean, confirm, see the result, then switch to the WeChat and advice tabs">

<sub>The demo uses made-up data (<code>SWEEP_DEMO=1</code>), nothing from a real machine. The app's interface is in Chinese for now.</sub>

</div>

## Install

Download **Sweep-&lt;version&gt;.dmg** from the [latest release](https://github.com/winbeau/sweep/releases/latest), open it, and drag **Sweep** into **Applications**.

The app is ad-hoc signed and not notarized by Apple, so macOS blocks the first launch. Run this once:

```bash
xattr -dr com.apple.quarantine /Applications/Sweep.app
```

Or try to open it once, then click **Open Anyway** in **System Settings › Privacy & Security**.

To see WeChat and the Trash, also turn Sweep on in **System Settings › Privacy & Security › Full Disk Access**. It works without it, minus those two.

Requires macOS 14 or later, on Apple silicon or Intel. The Liquid Glass interface needs macOS 26; earlier versions get a frosted panel.

<table>
<tr>
<td><img src="docs/images/clean-light.webp" alt="Clean tab"></td>
<td><img src="docs/images/wechat-light.webp" alt="WeChat tab"></td>
<td><img src="docs/images/advice-dark.webp" alt="Advice tab in dark mode"></td>
</tr>
</table>

## Usage

Click the broom in the menu bar. The first line says whether you need to do anything. Below it, everything is grouped by how to treat it:

| Group | What's in it | What Sweep does |
|---|---|---|
| **放心清** · Safe to clear | Caches from uv, npm, pip, Homebrew, Cargo, Go, Gradle, Xcode and Chrome, plus `target/debug` of each Rust project | Ticked for you; rebuilt when needed |
| **删了就没了** · Gone for good | Trash, installers in Downloads, colima, Android emulators | Left unticked; you pick one by one |
| **清了还会长回来** · Grows back | Caches you have already cleared three or more times | Left unticked; shows roughly how many days it takes to return |
| **自己决定** · Up to you | WeChat files, `~/Papers`, installed apps, anything in a protected location | Shown only; click to open in Finder |

Cleaning asks once more before it runs, because it **deletes permanently and skips the Trash**.

- **Shortcuts:** ⌘R rescan, ⌘, settings, ⌘1 / ⌘2 / ⌘3 switch tabs, Esc back or close, ⌘Q quit.
- **Daily scan:** 5 a.m. by default, read-only, and you can change the time.
- **Whitelist:** paths it must never touch go in `~/Library/Application Support/Sweep/whitelist.txt`, one per line.

### WeChat

Sweep only looks at files. It doesn't decrypt the databases and needs no key. It can clear caches, temporary files, and thumbnails or HD copies whose original is still there. Anything changed in the last 24 hours or shared through a hard link is skipped.

Files first move to a quarantine folder, and you can put them back. Quarantine is on the same disk as WeChat, so the space is only freed once you delete it for good. Nothing runs while WeChat is open.

### AI advice (optional)

Works with any OpenAI-compatible endpoint. Create `~/.config/sweep/ai.json`:

```json
{ "base_url": "https://api.deepseek.com", "model": "deepseek-chat", "api_key": "sk-..." }
```

The model looks things up through read-only tools: size per category, how often each was cleared, WeChat totals by type, and free space. There is no delete tool, and it never receives chat content, project names, file names or paths.

### Command line

Every release also includes the `sweep` command:

```bash
sweep scan                    # read-only; --json for JSON, --fast to re-measure only what changed
sweep clean                   # dry run of the safe group; --yes deletes, --trash moves to the Trash instead
sweep clean --tier oneTime    # dry run of the gone-for-good group; also needs --yes
sweep history                 # how often things were cleared and how fast they return
sweep insights                # suggestions for this Mac
sweep wechat                  # WeChat usage; --restore <batch> puts files back
sweep index                   # changes between scans; --record saves one now
sweep ai --ask                # ask the model; --models lists them, --model <name> switches
sweep loginitem install       # launch at login; uninstall to stop
sweep whitelist               # show the whitelist
```

## Why it won't delete the wrong thing

- **Only registered locations.** There is no "anything not blacklisted" rule. A path must be one of the directories in [`Targets.swift`](Sources/SweepCore/Model/Targets.swift).
- **Protected folders are refused outright,** subfolders included: Documents, Desktop, Pictures, Mail, Keychains, `Library/Application Support` and more.
- **No symlinks, no other volumes.** A link to your NAS is never followed.
- **Checked again right before deleting.** If a folder was swapped or an app reopened since the scan, it stops.
- **No `sudo`.** Only your home folder.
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
- The last result is stored locally, so the panel opens with content while the scan runs in the background. There is no polling and no idle animation.

## Build from source

Requires Xcode 26 or later.

```bash
git clone https://github.com/winbeau/sweep.git
cd sweep
swift build && swift test
./scripts/install.sh                 # build and install to /Applications; --login to launch at login
VERSION=0.2.0 ./scripts/release.sh   # dist/*.dmg, *.zip and SHA256SUMS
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
