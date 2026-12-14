# ClipMenu 2 release verification

## Before booking a screen

Book a screen and start the smoke only after a green headless run with
zero failures. Releases also require zero skips. Outside release runs,
the only allowed skip is the signed export check when no export path is given.

Use a clean checkout on a Mac. From the App package, run `swift build` and
`swift test`. Record the commit, warnings, test count, failures, and skips.
Use a disposable account with an expendable clipboard. Some existing tests
write the general pasteboard. The new paste round trip uses a private board
and collects events in memory.

For each release, follow [Build Debug for a test VM](../../AGENTS.md#build-debug-for-a-test-vm)
through the build-only export. Require zero warnings from the clean build.
In the same checkout, set `CLIPMENU_DEBUG_EXPORT` to the absolute path of
that release's build-only export directory containing the app and zip before
running `swift test`. Leave `CLIPMENU_SPARKLE` unset for the regular test
target. Confirm that `signedDebugExportMatchesCheckoutAndZip` ran and passed.

## Ten-minute GUI smoke per release

The times are estimates. Use a disposable single-display macOS session with
the signed Debug app, English UI, Accessibility granted, onboarding complete,
login off, and an empty scratch text field. Use a Debug-only backup folder.
Keep the release app untouched. Prepare snapshots of Debug preferences, data,
and backup files. Save the clipboard immediately before changing it.
Use only synthetic markers. Other clipboard managers may record them.

| Step | Minutes | Action and pass condition |
| --- | ---: | --- |
| 1. Menu | 1 | Launch only Debug through Launch Services. Confirm a single matching process, a visible status item, and a menu that opens and closes. Save the initial menu. A missing status item never passes. Follow the missing-item instructions below. |
| 2. Settings | 2 | Open Settings from the menu. Check General, then select each remaining pane in the order below. Each pane must render content with readable labels. Return to General, close, and reopen. Check that General stays selected. |
| 3. Launch on Login (L1) | 2 | In the disposable session only, turn login on, off, then on. Compare with macOS Login Items after each change. Reopen General and check the last state. Turn it off and confirm removal. Never approve a pending request for this check. |
| 4. History and paste | 4 | Confirm Date last used and automatic paste are on. Use a verified unused Debug History shortcut. Copy unique short markers A then B, waiting for each capture. Focus the empty scratch field. Press the shortcut to open History at the pointer, release modifiers, and check B above A. Choose A once. Require exactly A once in the field and on the clipboard, with no error or prompt. Log the four timestamps below. Reopen History and check A first, then dismiss. |
| 5. Quit | 1 | Confirm login is off. Quit only the tracked Debug process normally and verify it exits. Run the cleanup checks below even after failure. |
| **Total** | **10** | Record before and after evidence, both markers, and any blocked steps. |

**Step 1 with a missing status item.** When the release version of Ice 2
hides menu bar items, macOS 27 usually drops the unnotarized Debug status
item. In that case, take a screenshot and mark step 1 **blocked by environment**.
Continue step 4 through the History shortcut. In the release report, list
opening and closing the status menu as **not covered** for this run.

**Step 4 timing.** Label the run as VM or host. Use the same clock within
each run and record timestamps to the millisecond for **shortcut pressed**,
**popup visible**, **A chosen**, and **A first visible in the field**.
Compare the shortcut-to-popup and selection-to-paste intervals across runs.

The direct Debug sidebar has **General**, **Menu**, **Type**, **Action**,
**Shortcuts**, **Permissions**, **Backup & Restore**, **What's New**,
**Updates**, **About**, and **Uninstall**. Leave destructive controls alone.
Updates is inert in Debug. Opening that pane proves layout only.

If a shortcut belongs to another app, stop. A temporary History binding can
use Control-Option-Shift-Command-V only after checking it is free. The
copy-only fallback disables automatic paste. It proves selection and reorder
but cannot pass step 4. Stop on ambiguous focus, unexpected
permissions, missing markers, or an untracked Debug instance.

After exit, save final evidence. Restore the exact original Debug defaults,
including absent keys, by replacing the domain before importing. Restore the
data directory or its original absence, restore changed backup files, and
remove only files created by the run. Restore all saved clipboard types last.
Compare with the snapshots, including shortcuts and automatic paste. Stop
log capture and retain evidence. Report any mismatch.

## Coverage by check

Headless rows name Swift tests unless marked as build or harness checks.
GUI rows name the smoke step or a focused check for changes to that feature.
The focused checks are outside the ten-minute release budget.

| Check | Mode | Test or evidence |
| --- | --- | --- |
| Clean Debug build, no warnings | Headless | Build-only log from a fresh checkout |
| Debug identity, names, numeric version, build count and date, agent flag, channel, updater off, ClipMenu Dev signature, zip integrity, executable, resources, Sparkle | Headless | `signedDebugExportMatchesCheckoutAndZip` must pass for every release. Known skip only outside release runs when `CLIPMENU_DEBUG_EXPORT` is unset because no export path was supplied. |
| Release feed URL, key, build and marketing versions, title and download version | Headless | `releaseFeedPointsToTheCheckedInAppcast`, `UpdaterUITests`. The feed may trail a version bump. |
| Status item installation, replacement and menu commands | Headless | `StatusItemControllerCoverageTests`, `mainMenuContainsStandardCommandItems` |
| Visible status item, open, submenu traversal, dismissal and fresh menu | GUI | Steps 1 and 4. Check for a still-open menu before diagnosing stale rows. |
| Capture text, rich text, PDF, files, URLs and images, disabled types, empty payloads | Headless | `PasteboardReaderCoverageTests`, `ClipboardHashTests`, `PasterCoverageTests` |
| Poll interval, repeated ticks, changed clipboard during read, concealed, transient and generated markers, excluded front app | Headless | `PollIntervalTests`, `PasteboardMonitorCoverageTests`, `pollDropsRacingWriteAndReadsNextChangeOnce`, `PasteboardPrivacyTests`, `ExcludedAppTests` |
| Empty history, Clear History availability, copy after first open, C/B/A numbering and folders, title truncation | Headless | `reopeningMainMenuRefreshesHistoryAndClearCommand`, `MainMenuControllerCoverageTests` |
| Duplicate bumps last use, preserves creation and row count, size limits, created vs last-used order | Headless | `ClipStoreCoverageTests`, `HistoryBoundsTests`, `AtCapacityCaptureTests`, `selectingOlderClipCopiesBeforeOneCommandVAndReordersHistory` |
| Clear History sheet, modifier-click Actions menu | GUI | Focused check on disposable history. Cancel the sheet and verify the rows remain. |
| Clip selection, stale rows, copy before one Command-V pair, no post when disabled, sandboxed or denied | Headless | `LiveClipResolutionTests`, `selectingOlderClipCopiesBeforeOneCommandVAndReordersHistory`, `blockedPasteStillCopiesWithoutPosting` |
| Integer hotKeys defaults for ClipMenu (9/768), HistoryMenu (9/4352), SnippetsMenu (11/768), custom History (9/6912), malformed fallback, conflicts, unregister | Headless | `defaultCombosMatchLegacySchema`, `legacyShortcutNamesRequireIntegerCarbonFields`, `HotKeyRebindTests`, `dispatchesOnlyThePressedShortcutUntilUnregistered` |
| Global shortcut delivery, pointer popup, focus, paste once in another app and live reorder | GUI | Step 4. For status-menu selection changes, also choose A with automatic paste off and verify only the clipboard changes. |
| Settings navigation, saved tab, renamed backup pane, controls and switch round trips (L3) | Headless | `SettingsWindowControllerCoverageTests`, `savedLegacyPaneSelectionMigratesToSharedPane`, `loginTogglesAndSaveHistoryPersistAcrossReopening`, pane tests in `PreferencesPanesTests.swift` |
| Sidebar, app and shared pane strings in all eight locales, format arguments | Headless | `LocalizationCoverageTests`, `sidebarIncludesTheSharedBackupPaneAndChannelSpecificPanesInOrder`. PDF and URL are invariant abbreviations. The regular test build omits Updates but checks its shared strings. |
| Settings window opens and all 11 panes draw correctly | GUI | Step 2. For routing changes also open About from the menu and check About is selected. |
| Login intent (L1), pending approval survives Settings (L2), DragonKit 4.6.0 status handling (L4) | Headless | `loginTogglesAndSaveHistoryPersistAcrossReopening`, `debugPendingLoginShowsOnFromAnOffPreference`, `pendingLoginStaysOnAndOnlyUserTogglesWrite`. Opening the pane must issue no registration writes. |
| Actual login service registration and removal | GUI | Step 3 |
| Wizard eligibility, Welcome language and feature rows, Back, Continue, permission Skip, History, Features, Done, close vs resume | Headless | `OnboardingGateTests`, `OnboardingViewTests`, `WindowControllersCoverageTests` |
| First launch, quit mid-wizard, resume and finish or red close | GUI | Focused check in a fresh account. Confirm the saved step after relaunch and no wizard after deliberate completion. |
| Three editor columns, empty selection, folder and snippet creation, default labels, menu grouping, import/export contents | Headless | `SnippetEditorViewChromeTests`, `newFolderAndSnippetPersistWithDefaultLabels`, `MainMenuControllerCoverageTests`, `SnippetXMLTests` |
| Edit Snippets window, inline focus, Label and Content fields, Import and Export panels | GUI | Focused check. Create a folder and snippet, verify the menu entry and dismiss both file panels. |
| Folder bookmark, manual backup, unchanged result, newest 20, automatic daily check, restore list, safety copy, rollback | Headless | `FolderBackupStoreTests`, `BackupManagerTests`, `BackupRetentionTests`, `ClipMenuBackupPaneTests`, `SettingsBackupTests` |
| Automatic backup on quit | Headless | `quitWritesLatestSettingsOnlyWithAutomaticBackupEnabled`. Quit writes the settings sidecar. Manual backup and the daily launch check create snippet archives. |
| Folder picker, backup feedback and Restore confirmation | GUI | Focused check with a disposable folder. Check saved and unchanged feedback, then cancel Restore. |
| Helper freshness, prior run, shared folder refusal, installed path and process identity, build freshness, release process unchanged | Headless | Harness preflight and diagnostics. Compare with the expected build and process list. |
| Accessibility and screen capture grants, window titles, active pane, labels and screenshots | GUI | Harness preflight and steps 1–4. Capture before and after, then verify the side effect independently. |
| Log filter, stream restart, status-item hiding diagnostic | Headless | Harness log-stream and menu-bar key tests. Check that restart appends to the existing evidence. |
| Normal termination and final state capture | GUI | Step 5. Forced termination cannot prove quit behavior. |
| Defaults, data, clipboard and backup restoration, including absent keys and replaced files | Headless | Harness snapshot comparison after step 5. Harness backup and clipboard boundary tests cover unsafe paths and folder swaps. `SettingsBackupTests` covers app restore independently. |

Harness checks belong to the external verification tools. Swift tests do
not launch those tools, change system grants, or restore a live account.
