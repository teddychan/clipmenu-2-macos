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

        /// Icon absent, preference None, all three rows live; a Settings
        /// recorder for `hotKey` in an offscreen window, recording.
        func recording(_ hotKey: MenuHotKey) -> (RecorderBindingsHarness, ShortcutRecorderControl, NSWindow) {
            let harness = RecorderBindingsHarness(iconInstalled: false)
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
