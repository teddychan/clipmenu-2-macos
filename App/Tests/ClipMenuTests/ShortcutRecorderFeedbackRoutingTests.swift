import Testing
import AppKit
import Carbon.HIToolbox
@testable import ClipMenu

// Feedback goes to the pane that caused it, and only while its change is
// announced (PR 175 review round 4). Settings › Shortcuts and onboarding step
// 4 can be open together on the same bindings, so whichever pane's recorder
// observes first must not take the other pane's error, and an error no recorder
// showed must never appear later. Nested in the `.serialized`
// ShortcutRecorderViewCoverageTests, as the combo display reads the keyboard
// layout (TIS).

extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct RecorderFeedbackRoutingTests {
        typealias Kit = ShortcutRecorderTestKit
        typealias MenuHotKey = MainMenuController.MenuHotKey

        /// Both observer orders: the first pane's recorder is wired first.
        nonisolated static let orders: [[ShortcutRecorderPlacement]] = [[.settings, .onboarding], [.onboarding, .settings]]

        /// History cleared and its default refused, so Restore Defaults posts
        /// "Shortcut unavailable" for History.
        private func historyWillFailToRestore(_ harness: RecorderBindingsHarness) {
            harness.bindings.registerAll()
            harness.bindings.clear(.history)
            harness.registrar.refused = [MenuHotKey.history.defaultCombo]
        }

        /// One recorder per pane for `hotKey`, wired in `order`.
        private func recorders(_ harness: RecorderBindingsHarness, for hotKey: MenuHotKey,
                               in order: [ShortcutRecorderPlacement]) -> [ShortcutRecorderPlacement: ShortcutRecorderControl] {
            Dictionary(uniqueKeysWithValues: order.map { ($0, harness.control(for: hotKey, placement: $0)) })
        }

        @Test(arguments: orders)
        func restoreDefaultsFeedbackShowsOnlyInSettings(_ order: [ShortcutRecorderPlacement]) {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                historyWillFailToRestore(harness)
                let history = recorders(harness, for: .history, in: order)

                #expect(harness.bindings.restoreDefaults())
                #expect(history[.settings]?.shownText == "Shortcut unavailable")
                #expect(history[.onboarding]?.shownText == "Record Shortcut")
            }
        }

        @Test(arguments: orders)
        func endOfRecordingFeedbackShowsOnlyInThePaneThatRecorded(_ order: [ShortcutRecorderPlacement]) {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let optCmdK = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey))
                #expect(harness.bindings.rebind(.snippets, to: optCmdK) == .bound)
                let snippets = recorders(harness, for: .snippets, in: order)
                let onboarding = snippets[.onboarding]!, settings = snippets[.settings]!

                onboarding.mouseDown(with: Kit.mouseDown())
                harness.registrar.refused = [optCmdK]   // can't come back after capture
                onboarding.keyDown(with: Kit.key(kVK_Escape))
                #expect(onboarding.shownText == "Shortcut unavailable")
                #expect(settings.shownText == settings.displayText)
            }
        }

        /// Feedback for Settings posted while no Settings recorder exists is
        /// gone: a Settings pane opened afterwards never shows it, whatever
        /// changes follow.
        @Test(arguments: [false, true])
        func feedbackNoRecorderShowedNeverAppearsLater(onboardingOpen: Bool) {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                historyWillFailToRestore(harness)
                let onboarding = onboardingOpen ? harness.control(for: .history, placement: .onboarding) : nil

                #expect(harness.bindings.restoreDefaults())
                #expect(onboarding.map { $0.shownText == "Record Shortcut" } ?? true)

                let settings = harness.control(for: .history, placement: .settings)
                harness.bindings.changed()
                harness.bindings.clear(.snippets)
                #expect(settings.shownText == "Record Shortcut")
                #expect(onboarding.map { $0.shownText == "Record Shortcut" } ?? true)
            }
        }

        @Test func aReopenedSettingsPaneShowsTheNextRestoreDefaultsFeedback() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                historyWillFailToRestore(harness)
                weak var closed: ShortcutRecorderControl?
                autoreleasepool {
                    let first = harness.control(for: .history, placement: .settings)
                    closed = first
                    #expect(harness.bindings.restoreDefaults())
                    #expect(first.shownText == "Shortcut unavailable")
                }
                #expect(closed == nil)   // the pane closed and its recorder went

                let optCmdJ = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))
                #expect(harness.bindings.rebind(.history, to: optCmdJ) == .bound)
                let reopened = harness.control(for: .history, placement: .settings)
                #expect(reopened.shownText == reopened.displayText)

                #expect(harness.bindings.restoreDefaults())
                #expect(reopened.shownText == "Shortcut unavailable")
            }
        }
    }
}
