# Contributing

Bug reports, fixes and focused improvements are welcome.

## Development environment

- macOS 14 or later on Apple silicon
- Swift 5.10 or later (Xcode or the Command Line Tools)
- Optional: [ShellCheck](https://www.shellcheck.net/) for the install scripts

## Build and test

```bash
swift test                    # unit tests (no display access needed)
swift build -c release        # builds display-guard and DisplayGuardApp
bash -n scripts/*.sh && shellcheck -x scripts/*.sh
plutil -lint app/Info.plist launchd/*.plist.template
```

To try a local build without installing it, stop the installed app first (only one guard can hold `guard.lock`) and run `.build/release/DisplayGuardApp`, or install it with `scripts/install.sh --skip-build`.

## Visual checks

UI changes should come with snapshots. The snapshot mode renders the menu bar panel and the Settings window offscreen, in every language and in light and dark mode, using built-in sample data. It needs no permissions and does not touch your displays:

```bash
.build/release/DisplayGuardApp --snapshot /tmp/display-guard-snap
```

Attach the relevant PNG files to your pull request. Only regenerate `docs/screenshots/` when the README images need to change.

## Pull requests

- Keep each change focused, and add or update tests for behavior changes.
- Code, comments, log messages and CLI output are in English. User-facing UI strings go through the `L10n` dictionary and need English, Simplified Chinese and Japanese entries.
- Do not commit real display UUIDs, serial numbers, local paths or logs from your machine. Use placeholder UUIDs such as `00000000-0000-0000-0000-000000000001` in tests, examples and issue reports.
- Do not add dependencies that need privacy permissions (Accessibility, Screen Recording, Input Monitoring).
- Test HiDPI override changes with `display-guard hidpi … --dry-run` first. Never run the real `enable`, `add` or `disable` in automated tests: they write to `/Library/Displays/` with administrator rights. Any change to the privileged command must keep its inputs limited to validated hex IDs and Base64 data.
- Changes to private SPI usage (`CGSModes.swift`, `CADisplay` access) must keep the fallback behavior: a missing symbol or an unexpected layout must result in "no match", never in a wrong mode switch.
- CI (`swift test`, release build, ShellCheck, plist lint) must pass.
