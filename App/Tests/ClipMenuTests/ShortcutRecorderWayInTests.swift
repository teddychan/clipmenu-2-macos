import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
import DragonKit
@testable import ClipMenu

// Recording suspension end to end (#174, spec 6c): a recorder wired to real
// bindings on a fake registrar, the menu-bar icon absent and the preference
// None. For every way a recording ends, either Main comes back live and the
// icon is untouched, or Main fails to come back and the icon goes in at once
// with Show stored. Nested in the `.serialized` ShortcutRecorderViewCoverageTests,
// as the combo display reads the keyboard layout (TIS).

private let optCmdJ = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))
private let optCmdJPlist = ["keyCode": kVK_ANSI_J, "modifiers": cmdKey | optionKey]

/// Whether Main's re-registration at the end of a recording succeeds.
enum MainComesBack: CaseIterable, CustomStringConvertible {
    case registers, fails
    var description: String { self == .registers ? "registers" : "fails" }
}

extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct RecordingExitWayInTests {
        typealias Kit = ShortcutRecorderTestKit
        typealias MenuHotKey = MainMenuController.MenuHotKey

        /// Icon absent (or retained but hidden), preference None, all three rows
        /// live; a Settings recorder for `hotKey` in an offscreen window, recording.
        func recording(_ hotKey: MenuHotKey,
                       icon: IconState = .absent) -> (RecorderBindingsHarness, ShortcutRecorderControl, NSWindow) {
            let harness = RecorderBindingsHarness(icon: icon)
            harness.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
            harness.bindings.registerAll()
            let control = ShortcutRecorderPlacement.settings.makeControl(for: hotKey, bindings: harness.bindings)
            control.beep = { [weak harness] in harness?.beeps += 1 }
            let window = Kit.window(hosting: [control])
            control.mouseDown(with: Kit.mouseDown())
            #expect(control.isRecording)
            #expect(harness.registrar.held.isEmpty)
            return (harness, control, window)
        }

        func expectIconUntouchedAndMainLive(_ harness: RecorderBindingsHarness, on combo: HotKeyCenter.Combo,
                                            sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(harness.bindings.isLive(.main), sourceLocation: sourceLocation)
            #expect(harness.registrar.held[.main] == combo, sourceLocation: sourceLocation)
            #expect(harness.installs == 0, sourceLocation: sourceLocation)
            #expect(!harness.iconInstalled, sourceLocation: sourceLocation)
            #expect(harness.showStatusItem == 0, sourceLocation: sourceLocation)
        }

        func expectIconInstalledWithShowStored(_ harness: RecorderBindingsHarness,
                                               sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(!harness.bindings.isLive(.main), sourceLocation: sourceLocation)
            #expect(harness.installs == 1, sourceLocation: sourceLocation)
            #expect(harness.iconInstalled, sourceLocation: sourceLocation)
            #expect(harness.showStatusItem == 1, sourceLocation: sourceLocation)
        }

        // MARK: Recording another row (History)

        @Test(arguments: RecordingExit.allCases, MainComesBack.allCases)
        func everyExitFromHistoryKeepsAWayIn(_ exit: RecordingExit, _ main: MainComesBack) {
            let (harness, history, window) = recording(.history)
            if main == .fails { harness.registrar.refused = [MenuHotKey.main.defaultCombo] }

            exit.perform(on: history, in: window)
            #expect(!history.isRecording)
            switch main {
            case .registers: expectIconUntouchedAndMainLive(harness, on: MenuHotKey.main.defaultCombo)
            case .fails: expectIconInstalledWithShowStored(harness)
            }
            // The exit's own effect on History, and Snippets back live.
            switch exit {
            case .capture:
                #expect(harness.entry(.history) == optCmdJPlist)
                #expect(harness.registrar.held[.history] == optCmdJ)
            case .delete:
                #expect(harness.entry(.history) == ["cleared": 1])
                #expect(harness.registrar.held[.history] == nil)
            case .escape, .focusLoss, .windowResignKey, .windowClose:
                #expect(harness.entry(.history) == nil)
                #expect(harness.registrar.held[.history] == MenuHotKey.history.defaultCombo)
            }
            #expect(harness.registrar.held[.snippets] == MenuHotKey.snippets.defaultCombo)
        }

        // MARK: Recording Main itself

        /// Exits that leave Main's combo as it was. (Delete on Main with the
        /// icon absent beeps and keeps recording: see RecorderWiringTests.)
        nonisolated static let exitsKeepingTheCombo: [RecordingExit] = [.escape, .focusLoss, .windowResignKey, .windowClose]

        @Test(arguments: exitsKeepingTheCombo, MainComesBack.allCases)
        func everyExitFromMainKeepsAWayIn(_ exit: RecordingExit, _ main: MainComesBack) {
            let (harness, control, window) = recording(.main)
            if main == .fails { harness.registrar.refused = [MenuHotKey.main.defaultCombo] }

            exit.perform(on: control, in: window)
            #expect(!control.isRecording)
            #expect(harness.entry(.main) == nil)
            switch main {
            case .registers: expectIconUntouchedAndMainLive(harness, on: MenuHotKey.main.defaultCombo)
            case .fails: expectIconInstalledWithShowStored(harness)
            }
        }

        @Test func capturingANewMainComboThatRegistersLeavesTheIconAlone() {
            let (harness, control, window) = recording(.main)
            RecordingExit.capture.perform(on: control, in: window)
            #expect(harness.entry(.main) == optCmdJPlist)
            #expect(control.combo == optCmdJ)
            expectIconUntouchedAndMainLive(harness, on: optCmdJ)
            #expect(harness.beeps == 0)
        }

        /// Main's old combo can't come back, but the new one registers: the new
        /// one is the way in, so the icon stays out.
        @Test func capturingANewMainComboWhileTheOldOneCannotComeBackLeavesTheIconAlone() {
            let (harness, control, window) = recording(.main)
            harness.registrar.refused = [MenuHotKey.main.defaultCombo]
            RecordingExit.capture.perform(on: control, in: window)
            #expect(harness.entry(.main) == optCmdJPlist)
            expectIconUntouchedAndMainLive(harness, on: optCmdJ)
        }

        @Test func capturingAMainComboThatFailsWhileTheOldOneAlsoFailsInstallsTheIcon() {
            Kit.inLanguage(.en) {
                let (harness, control, window) = recording(.main)
                harness.registrar.refused = [MenuHotKey.main.defaultCombo, optCmdJ]
                RecordingExit.capture.perform(on: control, in: window)
                #expect(harness.entry(.main) == nil)
                #expect(control.combo == MenuHotKey.main.defaultCombo)
                #expect(harness.beeps == 1)
                #expect(control.shownText == "Shortcut unavailable")
                expectIconInstalledWithShowStored(harness)
            }
        }

        // MARK: The icon retained but hidden (review of PR 175)

        /// The item exists but is out of the menu bar: on failure the same item
        /// is revealed (not a second one created) and Show stored; on success
        /// it stays hidden and nothing in General changes.
        func expectHiddenItemOutcome(_ harness: RecorderBindingsHarness, _ main: MainComesBack,
                                     sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(harness.bar.items.count == 1, sourceLocation: sourceLocation)
            switch main {
            case .registers:
                #expect(harness.bindings.isLive(.main), sourceLocation: sourceLocation)
                #expect(harness.bar.item?.isVisible == false, sourceLocation: sourceLocation)
                #expect(harness.installs == 0, sourceLocation: sourceLocation)
                #expect(harness.showStatusItem == 0, sourceLocation: sourceLocation)
                #expect(harness.bindings.isMainRequired, sourceLocation: sourceLocation)
            case .fails:
                #expect(!harness.bindings.isLive(.main), sourceLocation: sourceLocation)
                #expect(harness.bar.item?.isVisible == true, sourceLocation: sourceLocation)
                #expect(harness.iconInstalled, sourceLocation: sourceLocation)
                #expect(harness.installs == 1, sourceLocation: sourceLocation)
                #expect(harness.showStatusItem == 1, sourceLocation: sourceLocation)
            }
        }

        @Test(arguments: RecordingExit.allCases, MainComesBack.allCases)
        func everyExitFromHistoryWithTheIconHiddenKeepsAWayIn(_ exit: RecordingExit, _ main: MainComesBack) {
            let (harness, history, window) = recording(.history, icon: .retainedHidden)
            #expect(harness.bar.item?.isVisible == false)
            #expect(!harness.iconInstalled)
            if main == .fails { harness.registrar.refused = [MenuHotKey.main.defaultCombo] }

            exit.perform(on: history, in: window)
            #expect(!history.isRecording)
            expectHiddenItemOutcome(harness, main)
            #expect(harness.registrar.held[.snippets] == MenuHotKey.snippets.defaultCombo)
        }

        @Test(arguments: exitsKeepingTheCombo, MainComesBack.allCases)
        func everyExitFromMainWithTheIconHiddenKeepsAWayIn(_ exit: RecordingExit, _ main: MainComesBack) {
            let (harness, control, window) = recording(.main, icon: .retainedHidden)
            if main == .fails { harness.registrar.refused = [MenuHotKey.main.defaultCombo] }

            exit.perform(on: control, in: window)
            #expect(!control.isRecording)
            #expect(harness.entry(.main) == nil)
            expectHiddenItemOutcome(harness, main)
        }

        /// Capture on Main: the new combo failing too reveals the hidden item.
        @Test(arguments: MainComesBack.allCases)
        func capturingOnMainWithTheIconHiddenKeepsAWayIn(_ main: MainComesBack) {
            let (harness, control, window) = recording(.main, icon: .retainedHidden)
            if main == .fails { harness.registrar.refused = [MenuHotKey.main.defaultCombo, optCmdJ] }

            RecordingExit.capture.perform(on: control, in: window)
            #expect(harness.entry(.main) == (main == .fails ? nil : optCmdJPlist))
            expectHiddenItemOutcome(harness, main)
        }

        /// Delete on Main with the icon hidden is refused like with no icon:
        /// a beep, and recording goes on. Escape then brings Main back, or
        /// reveals the icon when Main can't come back.
        @Test(arguments: MainComesBack.allCases)
        func deleteOnMainWithTheIconHiddenIsRefused(_ main: MainComesBack) {
            let (harness, control, window) = recording(.main, icon: .retainedHidden)
            if main == .fails { harness.registrar.refused = [MenuHotKey.main.defaultCombo] }

            RecordingExit.delete.perform(on: control, in: window)
            #expect(control.isRecording)
            #expect(harness.beeps == 1)
            #expect(harness.entry(.main) == nil)

            RecordingExit.escape.perform(on: control, in: window)
            #expect(!control.isRecording)
            expectHiddenItemOutcome(harness, main)
        }

        // MARK: The reveal refused at the end of recording (review round 2)

        /// Show stored and the icon visible, so Main may be cleared; then a
        /// History recorder starts recording and the icon is dragged out and
        /// won't come back (macOS refuses every reveal).
        func recordingHistoryWithMainClearedThenIconLost(historyHoldsMainsDefault: Bool = false)
            -> (RecorderBindingsHarness, ShortcutRecorderControl, NSWindow) {
            let harness = RecorderBindingsHarness(icon: .visible)
            harness.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
            harness.bindings.registerAll()
            #expect(harness.bindings.clear(.main) == .cleared)
            if historyHoldsMainsDefault {
                #expect(harness.bindings.rebind(.history, to: MenuHotKey.main.defaultCombo) == .bound)
            }
            let history = ShortcutRecorderPlacement.settings.makeControl(for: .history, bindings: harness.bindings)
            let window = Kit.window(hosting: [history])
            history.mouseDown(with: Kit.mouseDown())
            #expect(history.isRecording)
            harness.bar.item?.staysHidden = true
            harness.bar.item?.userHides()
            #expect(!harness.iconInstalled)
            return (harness, history, window)
        }

        /// The reveal doesn't take, so Main's unclaimed default is the way in.
        @Test(arguments: RecordingExit.allCases)
        func aRefusedRevealAtTheEndOfRecordingGivesMainItsDefault(_ exit: RecordingExit) {
            let (harness, history, window) = recordingHistoryWithMainClearedThenIconLost()

            exit.perform(on: history, in: window)
            #expect(!history.isRecording)
            #expect(harness.installs == 1)
            #expect(!harness.iconInstalled)
            #expect(harness.bindings.isLive(.main))
            #expect(harness.registrar.held[.main] == MenuHotKey.main.defaultCombo)
            #expect(harness.entry(.main) == nil)   // stored as the default ⇧⌘V
            #expect(harness.bindings.currentCombo(for: .main) == MenuHotKey.main.defaultCombo)
            #expect(harness.bindings.clear(.main) == .refusedMainNeeded)
        }

        /// History holds ⇧⌘V: Main doesn't take it, and nothing claims a way in.
        @Test func aRefusedRevealWithHistoryHoldingMainsDefaultTakesNothing() {
            let (harness, history, window) = recordingHistoryWithMainClearedThenIconLost(historyHoldsMainsDefault: true)

            RecordingExit.escape.perform(on: history, in: window)
            #expect(!history.isRecording)
            #expect(harness.installs == 1)
            #expect(!harness.iconInstalled)
            #expect(!harness.bindings.isLive(.main))
            #expect(harness.entry(.main) == ["cleared": 1])
            #expect(harness.registrar.held[.history] == MenuHotKey.main.defaultCombo)
            #expect(harness.bindings.isMainRequired)
            #expect(!harness.bindings.setIconPreferenceShown(false))
            #expect(harness.showStatusItem == 1)
        }

        /// ⇧⌘V won't register either: both remedies tried once, state truthful.
        @Test func aRefusedRevealWithMainsDefaultUnavailableEndsTruthfully() {
            let (harness, history, window) = recordingHistoryWithMainClearedThenIconLost()
            harness.registrar.refused = [MenuHotKey.main.defaultCombo]

            RecordingExit.escape.perform(on: history, in: window)
            #expect(!history.isRecording)
            #expect(harness.installs == 1)
            #expect(!harness.iconInstalled)
            #expect(!harness.bindings.isLive(.main))
            #expect(harness.entry(.main) == ["cleared": 1])
            #expect(harness.bindings.isMainRequired)
            #expect(harness.bindings.clear(.main) == .refusedMainNeeded)
            #expect(!harness.bindings.setIconPreferenceShown(false))
            #expect(harness.registrar.held[.history] == MenuHotKey.history.defaultCombo)
        }

        /// With the icon shown, Delete while recording Main clears it and the
        /// icon is left as it is.
        @Test func deleteOnMainWithTheIconShownClearsMain() {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            harness.bindings.registerAll()
            let main = ShortcutRecorderPlacement.settings.makeControl(for: .main, bindings: harness.bindings)
            main.beep = { [weak harness] in harness?.beeps += 1 }
            let window = Kit.window(hosting: [main])
            main.mouseDown(with: Kit.mouseDown())
            RecordingExit.delete.perform(on: main, in: window)
            #expect(!main.isRecording)
            #expect(harness.entry(.main) == ["cleared": 1])
            #expect(!harness.bindings.isLive(.main))
            #expect(harness.installs == 0)
            #expect(harness.beeps == 0)
            #expect(harness.bindings.isLive(.history) && harness.bindings.isLive(.snippets))
        }
    }
}
