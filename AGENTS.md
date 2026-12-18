# AGENTS.md

ClipMenu 2: a macOS clipboard-history menu-bar app, built as a SwiftPM package under `App/` on top of the shared DragonKit package.

## Project rules

### Building and running

- For hands-on testing next to an installed ClipMenu, build with `App/scripts/run-debug.sh`. It re-ids the bundle to `com.dragonapp.clipmenu-2.debug` / "ClipMenu 2 Debug", so it gets its own permissions (TCC), defaults domain and menu-bar slot, then installs it as `~/Applications/ClipMenu 2 Debug.app` (replacing the previous Debug copy; never `/Applications`, where the release lives) and launches it from there. It takes the build number and commit date as arguments and runs no git itself: read `git rev-list --count HEAD` and `git log -1 --format=%cI` first, then run `cd App && bash scripts/run-debug.sh <build-number> <commit-date>` as its own command. `App/scripts/run.sh` and pressing Run on `App/Package.swift` in Xcode both produce the release bundle id `com.dragonapp.clipmenu-2` and collide with the installed app.
- Launch an assembled `.app` with `open -n`, as the scripts do. Don't execute `Contents/MacOS/ClipMenu` directly from a script or tool: macOS then attributes the menu-bar item to the parent process and records its show/hide flag per bundle id in a system store that can't be reset by hand. The one exception is reading a launch-time `fatalError`/SIGTRAP message, which crash-log symbolication hides: run the **debug** bundle's binary directly once to see its stderr, never a release-id bundle.
- When assembling a `.app`, copy every `*.bundle` from the SwiftPM bin directory into `Contents/Resources` (the scripts and release workflows already do). Without DragonKit's strings bundle the UI shows raw `DragonKit.*` keys.
- In app code, load bundled resources through `AppResources.bundle`, not `Bundle.module`: SwiftPM's `.module` accessor doesn't look in `Contents/Resources` and `fatalError`s inside a packaged `.app`.
- Give every `NSStatusItem` an `autosaveName` namespaced by bundle id (see `StatusItemController`). A shared literal makes release and debug builds share one menu-bar identity, so hiding one hides the other.

### Build Debug for a test VM

Run three separate calls on the host. Use the same checkout for all three. Replace the example count and date in the third call with the first two results as literals. Keep that call free of wrappers, git commands, variables and command substitutions.

1. Read the build number.

```sh
cd ~/git/clipmenu-2-macos && git rev-list --count HEAD
```

2. Read the ISO commit date.

```sh
cd ~/git/clipmenu-2-macos && git log -1 --format=%cI
```

3. Choose a new absolute output directory under an existing parent, outside both Applications folders and any app bundle.

```sh
cd ~/git/clipmenu-2-macos/App && bash scripts/run-debug.sh --build-only /tmp/clipmenu-debug-1468 1468 2026-12-08T16:55:11+08:00
```

The script requires the pinned ClipMenu Dev identity in the host's login keychain. It creates `ClipMenu 2 Debug.app` and `ClipMenu 2 Debug.zip` in the output directory and prints both paths, the SHA-256 of `Contents/MacOS/ClipMenu` and the signing CDHash. It exits without stopping, installing or launching an app.

### Stage and run Debug in an offline guest

The host tests cover staging only. Run and verify `guest-run.sh` (staged as `run.sh`) only inside the guest VM, including dry runs. Check archive extraction, path and label refusals, disk detachment and the result report there.

The guest needs `/usr/bin/perl` (with its bundled JSON::PP), which writes `result.json`. `SHA256SUMS` proves the payload arrived intact, not who made it. Origin comes from the signer pin: in both modes `guest-run.sh` requires identifier `com.dragonapp.clipmenu-2.debug` and the ClipMenu Dev leaf certificate by its SHA-1 (`SIGNER_SHA1`, the same value as `SIGN_IDENTITY_SHA1` in `run-debug.sh`), and reports `signer is not ClipMenu Dev` otherwise. A new ClipMenu Dev identity needs that constant changed in both scripts.

1. On the host, complete the build-only steps above. Use the exported zip and a new absolute staging folder for each lane.

2. On the host, stage the zip and runner. Check that the command prints the folder and both SHA-256 digests.

```sh
cd ~/git/clipmenu-2-macos/App && bash scripts/stage-guest-payload.sh "/tmp/clipmenu-debug-1468/ClipMenu 2 Debug.zip" /tmp/clipmenu-input-A1468
```

3. At the guest console, use a fresh test account with no personal data on screen. Mount the staged folder as the root of read-only `/Volumes/QAINPUT` and a fresh writable disk at `/Volumes/QAOUTPUT`. Choose an unused alphanumeric label. Stage without launching.

```sh
cd ~ && /bin/bash /Volumes/QAINPUT/run.sh /Volumes/QAOUTPUT/result A1468
```

Wait for `/Volumes/QAOUTPUT/result/result.json` to report `staged`. Detach QAINPUT and run the local copy with the same label.

```sh
cd ~ && /bin/bash ~/QA/A1468/run.sh /Volumes/QAOUTPUT/result A1468 run
```

Check the updated report for `running`, version, build and process path, and look for `main.png` beside it. On failure, read the reason and use a new label for a new stage.

### Debug test hooks

With ClipMenu 2 Debug closed, run `open -n ~/Applications/"ClipMenu 2 Debug.app" --args --debug-pending-login`. For a normal launch without arguments, run this first:

```sh
defaults write com.dragonapp.clipmenu-2.debug DebugPendingLogin -bool YES
```

Open Settings → General. Launch on Login should be on, even if the stored preference was off. Each time the pane opens, it reads `requiresApproval`. Toggling updates the Debug preference without changing the macOS login item.

If you set the key, quit Debug after testing and remove it:

```sh
defaults delete com.dragonapp.clipmenu-2.debug DebugPendingLogin
```

Relaunch without the argument or key to read the real status. Release builds omit this hook.

### DragonKit

- Shared behavior (settings shell, About, What's New, Permissions, Uninstall, Updates, localization, design primitives) comes from the `dragon-kit` package at a version tag. Never fork or vendor it into the app: change dragon-kit, tag a release there, and raise the requirement in `App/Package.swift`.
- Set `LocalizationManager.shared.appStringsBundle` at launch before any `L()` call.
- Backup uses DragonKit's `BackupSettingsPane`. ClipMenu supplies its snippet, settings and action payload operations through `ClipMenuBackup`; preserve existing `.clipbackup` files and pre-restore safety snapshots. Automatic backup and clipboard-history export controls stay app-owned. Settings stay flat `@AppStorage` rather than `DragonSettingsStore`.
- The support link in `App/Sources/ClipMenu/AboutConfig.swift` names the pre-rename repo `teddychan/clipmenu-2` on purpose. DragonKit CONFORMANCE §R15 requires the support repo to equal the page slug, and GitHub redirects the old URL, so leave it until DragonKit accepts the `-macos` suffix.

### Sync and backup

- Don't reintroduce iCloud, CloudKit or `NSUbiquitousKeyValueStore` sync; the user-chosen backup folder is the sync mechanism. Those entitlements aren't provisioned for the Developer ID / Homebrew build, so iCloud sync silently did nothing there, while a folder in Dropbox or iCloud Drive works on every channel.

### Tests

- Write tests with Swift Testing (`@Test`/`@Suite`), not XCTest. ViewInspector is linked only by the `ClipMenuTests` target, never by the app product.
- Don't chase unit coverage of window hosting, `@main`/app-delegate lifecycle or Carbon hot-key registration; they can't run headlessly. Extract the logic into a pure helper and test that (as `ManualReorder` does for snippet drag-reorder).

## Agent skills

### Issue tracker

Issues live in GitHub Issues for teddychan/clipmenu-2-macos (via the `gh` CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary: needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root, created lazily. See `docs/agents/domain.md`.
