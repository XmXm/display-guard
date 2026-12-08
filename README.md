# DisplayGuard

[![CI](https://github.com/XmXm/display-guard/actions/workflows/ci.yml/badge.svg)](https://github.com/XmXm/display-guard/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 14+ | Apple silicon](https://img.shields.io/badge/macOS-14%2B%20%7C%20Apple%20silicon-black?logo=apple)
![Swift 5.10+](https://img.shields.io/badge/Swift-5.10%2B-F05138?logo=swift&logoColor=white)

A small macOS menu bar app and CLI that keep external displays at the resolution, refresh rate and color encoding you chose, and restore them after power cycles, sleep/wake, reconnects and reboots. It needs no privacy permissions.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-dark.png">
    <img src="docs/screenshots/panel-light.png" alt="DisplayGuard menu bar panel" width="330">
  </picture>
  &nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-dark.png">
    <img src="docs/screenshots/settings-light.png" alt="DisplayGuard Settings window" width="480">
  </picture>
</p>

## Problem & Why DisplayGuard

External monitors on macOS drift away from the mode you set, especially over HDMI:

- **YCbCr instead of RGB.** After a reconnect or wake, macOS often negotiates YCbCr or limited-range RGB with HDMI monitors. Text looks soft and colors look washed out.
- **Lost HiDPI mode or refresh rate.** The display comes back at 1x or 60 Hz instead of, say, 2560×1440 HiDPI (5120×2880 backing) at 75 Hz. The HiDPI mode may even disappear from the public mode list after that.
- **Flaky adapters.** Some USB-C→HDMI adapters wake up with wrong brightness or gamma until the link is renegotiated.

Existing tools reapply settings when you open them, but they miss hotplug timing, retry poorly, or stop working once you quit them. DisplayGuard runs as a lightweight LaunchAgent, reacts to display and wake events, and settles each display back to its target with bounded retries.

## Features

- **Menu bar app.** Shows each external display's state. From the panel you can change the resolution, refresh rate and color mode, pause guarding, recalibrate immediately, and read recent logs.
- **Separate resolution and refresh rate.** The resolution menu lists each resolution once (no duplicates per refresh rate) and shows a short list of common scaling steps by default, with **Show All Modes** for the rest. A separate Hz menu lists the refresh rates available at the chosen resolution.
- **Settings window.** A native Settings window with the same per-display controls as the panel (resolution, refresh rate, color mode, color link retrain), plus language, auto guard, retry delays, per-display guard options, HiDPI overrides, and quick access to the config and log files.
- **Built-in HiDPI override.** Turns on the standard HiDPI steps for a monitor, adds custom HiDPI resolutions, or removes the override, from Settings or with `display-guard hidpi`. See [Built-in HiDPI Override](#built-in-hidpi-override).
- **Localization.** English, 简体中文 and 日本語. The language follows the system by default (anything else falls back to English) and can be switched in Settings with immediate effect.
- **Hidden HiDPI modes.** When the public CoreGraphics API stops listing a scaled HiDPI mode, DisplayGuard finds it in the CGS mode table and switches back to it, so you do not need to replug the cable.
- **RGB full range.** Sets the CADisplay color encoding (`RGBFullRange`, 8-bit, SDR) and verifies that it took effect.
- **Safe color link retrain.** Optionally renegotiates the link when a display connects, by briefly switching the color encoding without changing the CG mode. The HiDPI mode is never lost this way.
- **One engine, one instance.** The app and the CLI share the same engine. A lock file guarantees that only one guard runs at a time.
- **No privacy permissions.** No Accessibility, Screen Recording or Input Monitoring access is required.

## Quick Start

### Option 1: Download Prebuilt App (macOS 14+ Apple Silicon)

1. Download the latest `DisplayGuard-<version>-macos-arm64.dmg` from [Releases](https://github.com/XmXm/display-guard/releases/latest) and drag **DisplayGuard** into **Applications**. Alternatively, download the `.zip`, which also contains the `display-guard` CLI.
2. The app is ad-hoc signed and not notarized (the project has no Apple Developer ID), so Gatekeeper blocks a downloaded copy. Clear the quarantine flag once:

   ```bash
   xattr -dr com.apple.quarantine /Applications/DisplayGuard.app
   ```

   If you use the CLI from the zip, clear its flag too (`xattr -d com.apple.quarantine display-guard`) and move it somewhere on your `PATH`, such as `~/.local/bin`.
3. Open DisplayGuard. Click **Guard Current** on each display that is already in the mode you want; you can change targets later from the panel or Settings.
4. To start DisplayGuard at login, add it in **System Settings → General → Login Items**.

You can check the downloads against `SHA256SUMS.txt` from the same release with `shasum -a 256 -c SHA256SUMS.txt`.

### Option 2: Build & Install from Source (includes LaunchAgent + CLI)

Requirements: macOS 14 or later (tested on Apple silicon) and a Swift toolchain (Xcode or the Command Line Tools).

```bash
git clone https://github.com/XmXm/display-guard.git
cd display-guard
scripts/install.sh
```

This builds both executables, installs `/Applications/DisplayGuard.app` and `~/.local/bin/display-guard`, creates a config from the displays that are currently connected, and starts a LaunchAgent. The LaunchAgent starts DisplayGuard at login and restarts it after a crash, so you do not need a Login Items entry. A locally built app has no quarantine flag, so Gatekeeper does not block it.

Set each display to the mode you want in System Settings before the first install, because `init` records whatever mode each display is in at that moment. You can change the targets later from the panel.

If you switch from the prebuilt app to a source install, remove DisplayGuard from Login Items first. Otherwise it is started twice at login; the second copy exits because of the single-instance lock, so this is harmless but untidy.

## Built-in HiDPI Override

macOS does not offer a HiDPI ("Retina") mode for most 2560×1440 monitors, so the 5120×2880 backing mode that makes 1440p look sharp is normally unavailable. macOS adds such modes only when a display override exists at `/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<vendor>/DisplayProductID-<product>`.

DisplayGuard can manage that override for you, in **Settings → Displays → HiDPI Override** or with the CLI:

```bash
display-guard hidpi status                     # override path and installed HiDPI resolutions per display
display-guard hidpi enable --dry-run           # preview the standard steps (e.g. 2560×1440, 2304×1296, 2048×1152, 1920×1080, …)
display-guard hidpi enable                     # install them; existing entries are kept
display-guard hidpi add 2240x1260              # add a custom logical HiDPI resolution
display-guard hidpi disable                    # remove this monitor's override file
```

- **Which displays.** Without `--uuid`, `hidpi` acts on every online external display. The override belongs to a monitor *model* (vendor and product ID), so several displays of the same model are handled once.
- **Standard steps** are 100, 90, 80, 75, 62.5 and 50% of the panel's native width, keeping its aspect ratio (for a 2560×1440 panel: 2560×1440, 2304×1296, 2048×1152, 1920×1080, 1600×900, 1280×720). `enable` merges them into an existing override and keeps all existing entries; if every standard step is already there, it reports that nothing needs to change and writes nothing.
- **Custom** resolutions for `add` are written as `WxH` or `W×H` (for example `2240x1260`). Width and height must be positive even numbers, with the width between 640 and 7680 and the height between 480 and 4320. They are merged with the existing list, deduplicated and sorted by area.
- **Backups.** Before overwriting or removing an existing override file, DisplayGuard copies the original to `~/Library/Application Support/DisplayGuard/override-backups/DisplayVendorID-<vendor>-DisplayProductID-<product>-<timestamp>.plist`. `--dry-run` makes no backup because it changes nothing.
- **Writing needs an administrator password.** DisplayGuard asks through the standard macOS authorization dialog. If you cancel, nothing changes.
- **The write is atomic and confined to the override directory.** The plist is staged in a temporary file inside the monitor's own `DisplayVendorID-<vendor>` directory, never in `/tmp`. It is then set to `root:wheel 644` and moved into place. Vendor and product IDs are validated as hex, and the plist travels as Base64, so nothing from user input reaches the shell. `disable` removes only that model's single `DisplayProductID-<product>` file, never a directory or symlink. This affects **every display of that model**, not just the one you selected.
- **Use `--dry-run`** with `enable`, `add` or `disable` to print the target path, the resolution list and the plist without writing anything.
- **Reconnect the display, or sign out and back in**, after any change; macOS only reads overrides when the display is set up.

Once the HiDPI mode exists, the guard keeps the display in it and brings it back when macOS later hides it from the public mode list (see [Hidden HiDPI modes](#architecture--design-notes)). Without an override you can still use DisplayGuard for refresh rate, color encoding and any HiDPI modes macOS already offers.

## Install & Uninstall

```bash
scripts/install.sh                         # build, install app + CLI, create config if missing, (re)load LaunchAgent
scripts/install.sh --skip-build            # reuse .build/release/{DisplayGuardApp,display-guard}
scripts/install.sh --retrain-uuid <uuid>   # mark a display for retrain-on-connect when creating the config (repeatable)
scripts/install.sh --uninstall-crisp       # after DisplayGuard is running, quit and remove the Crisp cask
scripts/uninstall.sh                       # stop and remove the app, CLI and LaunchAgent; keep config and logs
```

You can run `install.sh` from any directory, and running it again is safe:

1. Runs `swift build -c release`, which produces `DisplayGuardApp` and `display-guard`.
2. Ensures that no other instance is left running: it boots out the LaunchAgent, sends SIGTERM to any remaining `DisplayGuard`, `DisplayGuardApp` or legacy `display-guard daemon` processes, and sends SIGKILL to anything still running after 10 seconds.
3. Assembles `/Applications/DisplayGuard.app` from the binary, `app/Info.plist` and, if present, `app/AppIcon.icns`, then ad-hoc signs it (`codesign --sign -`) and verifies the signature. The script never uses sudo, so your user needs write access to `/Applications`. It only replaces an existing app whose bundle identifier matches its own.
4. Installs the CLI to `~/.local/bin/display-guard`.
5. Runs `display-guard init` only if `~/.config/display-guard/config.json` does not exist. An existing config is never overwritten.
6. Renders `launchd/io.github.xmxm.display-guard.plist.template` with your real home path, lints it with `plutil`, and installs it to `~/Library/LaunchAgents/`.
7. Bootstraps the agent into `gui/<uid>` and checks that exactly one instance is running, and that it is the one from `/Applications/DisplayGuard.app`.
8. With `--uninstall-crisp` (off by default), it also removes the Crisp cask, but only after DisplayGuard is confirmed running:
   - It reads the cask metadata with `brew info --cask --json=v2` and refuses to continue if the metadata references `/Library/Displays`. It does not use `brew cat`, which can turn on Homebrew developer mode.
   - It records metadata and the SHA-256 of every file under `/Library/Displays/Contents/Resources/Overrides/`, quits Crisp, and runs `brew uninstall --cask crisp` without `--zap`.
   - It then checks the overrides again and fails, printing a diff, if anything changed.

`uninstall.sh` stops the agent and every instance, then removes the app (after checking its bundle identifier), the LaunchAgent plist and the CLI. Your config, the log file and `/Library/Displays/` are left untouched, and the script prints their paths.

### Signing & Gatekeeper

DisplayGuard is not notarized; the project has no Apple Developer ID. Both the release assets and local builds are ad-hoc signed (`codesign --sign -`).

- **Release downloads** (`.dmg` / `.zip`, built by the [Release workflow](.github/workflows/release.yml) from the tagged source on GitHub Actions) carry the quarantine flag, so Gatekeeper blocks them until you run `xattr -dr com.apple.quarantine /Applications/DisplayGuard.app`.
- **Source installs** with `scripts/install.sh` are built on your Mac and never downloaded, so they carry no quarantine flag and Gatekeeper does not block them.

To release a new version, bump `CFBundleShortVersionString` in `app/Info.plist` and the CLI version, then push a matching tag such as `v0.4.0`. `scripts/package-release.sh` refuses to package if the tag and the versions disagree.

### Launch and quit behavior

| Situation | Behavior |
|---|---|
| Login | The LaunchAgent starts the app (`RunAtLoad`). |
| Crash (non-zero exit) | launchd restarts it, at most once every 10 s (`KeepAlive.SuccessfulExit = false`, `ThrottleInterval = 10`). |
| **Quit** from the menu | The app exits with status 0 and stays quit until the next login or a manual start. |
| Manual start | `launchctl kickstart gui/$(id -u)/io.github.xmxm.display-guard` (preferred) or `open -a DisplayGuard`. |
| Second launch | `guard.lock` keeps a single instance: a second app activates the running one and exits 0, and `display-guard daemon` exits 1. |

To stop corrections temporarily without quitting, use the guard switch in the panel.

## Menu Bar App & Settings

**Panel**

- **Header:** an overall status line, the guard on/off switch, and **Calibrate**, which runs one pass immediately.
- **One card per external display:**
  - Name, the last 4 characters of the UUID, and a status icon: compliant, deviating, asleep, or not guarded.
  - A compact hint line, shown only when the display deviates from its target (for example `Color: 8-bit YCbCr 4:4:4 Limited → 8-bit RGB Full`).
  - A resolution row with two menus: the resolution, grouped by HiDPI / 1x, showing common steps by default plus the current and target resolutions, with hidden CGS modes tagged `[hidden]` and a **Show All Modes** option; and a refresh rate menu for that resolution. Changing the resolution keeps the target refresh rate when the new resolution supports it, and otherwise picks the highest one available.
  - A color menu listing the encodings available at the current timing, plus a button that retrains the color link of this display.
- **Unconfigured displays** offer **Guard Current**, which saves their current state as the target.
- **Logs:** a collapsible section showing the recent guard log.
- **Footer:** **Settings…**, **Logs**, **Quit**.

When you pick a mode in the panel, DisplayGuard first saves it as the new target in `config.json` and then switches, so the guard never reverts your manual choice. The color retrain button works on any configured display, regardless of `retrainOnConnect`.

**Settings**

- **General:** language (System Default / English / 简体中文 / 日本語), auto guard, and retry delays (comma-separated seconds, validated, with a reset to the defaults).
- **Displays:** every configured display with its Online / Asleep / Offline status, plus online displays that are not guarded yet (with **Guard Current**).
  - Online and asleep displays have the same controls as the panel: resolution, refresh rate, color mode and color link retrain. Retrain is disabled while a display is asleep.
  - Every configured display has toggles for retrain on connect and for restoring ColorSync gamma, and a button to remove it from the config. Offline displays show their target summary.
  - Online displays have a **HiDPI Override** row: its status (`Active (N modes)` or `Not installed`), **Enable HiDPI**, **Add Custom…** and **Disable**. Disable asks for confirmation and warns that it affects all displays of the same model; the original file is backed up first. After a change, a notice reminds you to reconnect the display or sign out.
- **Files:** the config and log paths, with buttons to open the raw JSON, reveal the config in Finder, or open the log file.

Every change is written to `config.json` immediately and takes effect without a restart.

## CLI Usage

```bash
display-guard status [--json] [--config <path>]
display-guard init   [--force] [--config <path>] [--retrain-uuid <uuid>]...
display-guard apply  [--retrain] [--uuid <uuid>]... [--dry-run] [--config <path>]
display-guard daemon [--config <path>] [--verbose]
display-guard hidpi status  [--json] [--uuid <uuid>]
display-guard hidpi enable  [--uuid <uuid>] [--dry-run]
display-guard hidpi add <WxH> [--uuid <uuid>] [--dry-run]
display-guard hidpi disable [--uuid <uuid>] [--dry-run]
```

- `status` lists online external displays: UUID, display ID, logical and pixel size, HiDPI, refresh rate, and the current color mode, bit depth and HDR mode.
- `init` writes a config from the displays that are currently online. It refuses to overwrite an existing file without `--force`. Every entry gets `RGBFullRange`, 8-bit, SDR and `restoreGamma: true`. `--retrain-uuid` sets `retrainOnConnect: true` for that display, and the display must be online.
- `apply` runs one pass and does nothing if every display already matches its target. `--retrain` retrains displays that have `retrainOnConnect: true` and forces a gamma restore. `--dry-run` prints the plan without changing anything.
- `daemon` runs the guard headless in the foreground. This is meant for debugging; the menu bar app is the normal resident guard, and `daemon` exits with status 1 while the app holds `guard.lock`.
- `hidpi` manages the system display override of the monitor model (see [Built-in HiDPI Override](#built-in-hidpi-override)). Without `--uuid` it applies to every online external display, once per model. `enable`, `add` and `disable` ask for an administrator password unless `--dry-run` is given or there is nothing to change, and they back up an existing override before changing it.
- Exit codes: `0` means success (displays that are online but asleep are reported as skipped), `1` means at least one display failed, and `2` means a usage error.

The app and the CLI read and write the same `config.json`.

## Configuration Schema

Default path: `~/.config/display-guard/config.json`. Every command accepts `--config <path>`. See [`config.example.json`](config.example.json).

| Key | Type | Default | Description |
|---|---|---|---|
| `language` | `"system"` \| `"en"` \| `"zh-Hans"` \| `"ja"` | `"system"` | UI language. `system` follows the macOS preferred languages and falls back to English. |
| `guardEnabled` | bool | `true` | Auto guard on/off (the switch in the panel). |
| `retryDelaysSeconds` | number[] | `[1.5, 4.0, 8.0]` | Delays of the passes that run after an event, so the link has time to settle. |
| `displays[].uuid` | string | required | Display UUID, as printed by `display-guard status`. |
| `displays[].name` | string | optional | A label for the display. |
| `displays[].width` / `height` | int | required | Logical resolution. |
| `displays[].hidpi` | bool | required | Use the 2× backing mode. |
| `displays[].refreshRate` | number | required | Refresh rate in Hz. |
| `displays[].colorMode` | string | `"RGBFullRange"` | CADisplay color encoding. |
| `displays[].bitDepth` | int | `8` | Bit depth. |
| `displays[].hdrMode` | string | `"SDR"` | HDR mode. |
| `displays[].restoreGamma` | bool | `true` | Restore ColorSync gamma after a change, a connect or a wake. |
| `displays[].retrainOnConnect` | bool | `false` | Retrain the color link once when the display is hot-plugged. Useful for flaky adapters. |

Older configs without `language` or `guardEnabled` load unchanged.

## Architecture & Design Notes

```
launchd  (LaunchAgent io.github.xmxm.display-guard, gui/<uid>)
└─ DisplayGuard.app  (menu bar, LSUIElement)  stdout/stderr → ~/Library/Logs/display-guard.log
   └─ DisplayGuardEngine  (DisplayGuardCore, also used by `display-guard daemon`)
      ├─ CGDisplayRegisterReconfigurationCallback   hotplug / reconfiguration
      ├─ NSWorkspace didWake / screensDidWake       wake
      ├─ config directory watcher                   hot reload, guardEnabled
      └─ DaemonCoordinator                          debounce + staged retries (retryDelaysSeconds)
         └─ Reconciler, once per pass, per display:
            1. CG mode: resolution, HiDPI, refresh rate (falls back to hidden CGS modes)
            2. optional link retrain: toggle the CADisplay encoding, keeping the CG mode
            3. CADisplay color mode, bit depth, HDR, then verify
            4. ColorSync gamma restore, if something changed or the display just connected or woke
```

- **Idempotent.** A display that already matches its target is left alone: no mode switch and no flicker.
- **No feedback loops.** Reconfiguration events caused by DisplayGuard's own switches are ignored during a 2.5 s cooldown and while a pass is running. Any new event cancels the pending passes and restarts the retry schedule.
- **Retrain rules.**
  - Retrain happens only when a display is hot-plugged and has `retrainOnConnect: true`.
  - A connect within 15 s of a wake (in either order) counts as a wake reconnect and only restores gamma.
  - The first pass after startup never retrains.
  - If the display is asleep, or CADisplay is not ready yet (0×0 timing), the retrain is deferred to the next pass. The last pass always clears it, so it cannot loop forever.
  - If the encoding is already off target, the color fix itself acts as the retrain.
- **Hidden HiDPI modes.**
  - After a display leaves a scaled HiDPI mode, `CGDisplayCopyAllDisplayModes` may stop listing it. DisplayGuard enumerates the CGS mode table (`CGSGetNumberOfDisplayModes` / `CGSGetDisplayModeDescriptionOfLength`) and keeps modes that are usable, have a density of at least 1.5, and are not already in the public list. These show up as `[hidden]`.
  - Public modes win when both lists match.
  - Before switching to a hidden mode, DisplayGuard re-enumerates to confirm the mode ID, then calls `CGSConfigureDisplayMode` inside `CGBeginDisplayConfiguration` / `CGCompleteDisplayConfiguration`.
- **Threading.** Corrections run on a serial background queue. CADisplay and NSScreen calls hop to the main thread, and the main thread never waits on that queue.
- **Config hot reload.** Saving from the UI is an atomic write. External edits are picked up by the directory watcher and trigger one extra pass. While the file is invalid, the engine keeps the last valid config and refuses to write, so your edit is never clobbered.
- **Logging.** ISO 8601 lines go to stdout, which launchd redirects to the log file. The app keeps the last 100 lines in memory for the panel.
- **Single instance.** `~/.config/display-guard/guard.lock` (`flock`) is shared by the app and `display-guard daemon`.
- **System overrides.** HiDPI modes for many monitors depend on a display override under `/Library/Displays/Contents/Resources/Overrides/`. The guard and the install scripts only read that directory. It is written only when you explicitly run `display-guard hidpi enable/add/disable` or use the HiDPI Override buttons in Settings, and each write goes through the macOS administrator prompt.
- **Offscreen snapshots.** `DisplayGuard --snapshot <dir>` renders the panel and Settings window to PNG files in each language and in light and dark mode. It needs no permissions and does not touch the displays.

## Troubleshooting

```bash
launchctl print gui/$(id -u)/io.github.xmxm.display-guard | grep -E 'state|pid|last exit'
tail -f ~/Library/Logs/display-guard.log
display-guard status
display-guard apply --dry-run
display-guard apply --retrain --uuid <uuid>
launchctl kickstart -k gui/$(id -u)/io.github.xmxm.display-guard   # restart the app
pgrep -lf 'DisplayGuard|display-guard daemon'                  # there should be exactly one
```

- **No menu bar icon.** Check `state` and `last exit code` in the `launchctl print` output:
  - `not running` with exit code 0 means the app was quit; start it again with `launchctl kickstart`.
  - A non-zero exit code means it crashed; check the log.
- **The app does not start or reports a signature error.** Run `codesign --verify --strict /Applications/DisplayGuard.app`, then `scripts/install.sh --skip-build` to reassemble and re-sign it.
- **`Bootstrap failed: 5`.** The previous instance was still unloading; run the installer again (it already retries a few times). The agent is limited to Aqua sessions, so bootstrapping over SSH also fails.
- **The target HiDPI mode is missing (`no CG mode matches`).** First run `display-guard hidpi status` to check that the display override still exists and contains the resolution; after `hidpi enable` or `add`, reconnect the display or sign out. Normally `apply --dry-run` shows `... -> 2560x1440 HiDPI (5120x2880) @75.00Hz [hidden]`. If it still finds no match, a macOS update may have changed the CGS SPI. Replug the cable as a workaround and check `Sources/DisplayGuardCore/CGSModes.swift`.
- **Still YCbCr or washed out.** Compare `colorMode` in `display-guard status` with the target, run `apply --dry-run` to see the plan, then run `apply`. For adapters, enable `retrainOnConnect`.
- **Two tools fighting over the display.** Make sure Crisp or similar tools are quit or uninstalled. Instances of DisplayGuard 0.2 and later exclude each other through `guard.lock`, but the 0.1 headless daemon does not, which is why the installer stops it.
- **A config change has no effect.** Look for a parse error in the log. While the file is invalid, the last valid config stays in use.
- **A HiDPI change has no effect.** macOS only reads overrides when it sets up the display, so reconnect the display or sign out and back in. If the administrator dialog was cancelled, nothing was written; check with `display-guard hidpi status`.
- **Known limit.** Before login the LaunchAgent is not running, so the login window may still show YCbCr. The display is corrected right after login.

## Privacy & SPI Disclaimer

DisplayGuard links only system frameworks: CoreGraphics, QuartzCore, AppKit and ColorSync. It requests no TCC permissions, has no entitlements, and sends nothing over the network. The only privileged operation is the optional HiDPI override write. It goes through the standard macOS administrator prompt; DisplayGuard installs no privileged helper and has no background root process.

It does use private, undocumented interfaces:

- `CADisplay` through the Objective-C runtime.
- `CGSGetNumberOfDisplayModes`, `CGSGetDisplayModeDescriptionOfLength` and `CGSConfigureDisplayMode`, resolved at runtime with `dlsym`.

If a symbol disappears, DisplayGuard falls back to the public API instead of failing to launch. If a struct layout changes, the target mode simply fails to match and is reported as an error; DisplayGuard never switches to a wrong mode.

Private interfaces can change in any macOS release. Use DisplayGuard at your own risk; it is not affiliated with or endorsed by Apple.

## License

DisplayGuard is released under the [MIT License](LICENSE). Third-party attributions are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Acknowledgments

- [didriksg/Crisp](https://github.com/didriksg/Crisp) (MIT License): the CGS display-mode struct layout and function signatures used for hidden HiDPI modes are based on its open-source code, and the HiDPI override writer follows its approach of staging the file inside the override directory and moving it into place atomically. Attribution and the copyright notice are kept in the source files and in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
