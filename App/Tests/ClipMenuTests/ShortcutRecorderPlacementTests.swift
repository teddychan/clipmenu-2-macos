import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
import DragonKit
@testable import ClipMenu

// Keyboard and VoiceOver in both places the recorder appears (#174, spec 7a):
// Settings › Shortcuts and onboarding step 4. Each recorder is built the way
// its pane builds it (`ShortcutRecorderPlacement.makeControl`: same wiring,
// same row label source, same frame size) on a fake registrar, so every test
// runs once per pane. Nested in the `.serialized` ShortcutRecorderViewCoverageTests,
// as the combo display reads the keyboard layout (TIS).

extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct RecorderPlacementTests {
        typealias Kit = ShortcutRecorderTestKit
        typealias Placement = ShortcutRecorderPlacement
        typealias MenuHotKey = MainMenuController.MenuHotKey

        nonisolated static let languages: [DragonLanguage] = [.en, .zhHant]

        /// A recorder for `hotKey` as `placement` builds it, its beeps counted
        /// by the harness.
        func recorder(_ placement: Placement, _ hotKey: MenuHotKey,
                      on harness: RecorderBindingsHarness) -> ShortcutRecorderControl {
            let control = placement.makeControl(for: hotKey, bindings: harness.bindings)
            control.beep = { [weak harness] in harness?.beeps += 1 }
            return control
        }

        /// An offscreen window holding `controls` at the placement's size.
        func window(_ placement: Placement, _ controls: [ShortcutRecorderControl]) -> NSWindow {
            let window = Kit.window(hosting: controls)
            for control in controls { control.setFrameSize(placement.size) }
            return window
        }

        /// The label the pane shows beside the row, without a trailing colon.
        func visibleRowLabel(_ placement: Placement, _ hotKey: MenuHotKey) -> String {
            switch placement {
            case .settings:
                let key = [MenuHotKey.main: "Main Menu:", .history: "History Menu:", .snippets: "Snippets Menu:"][hotKey]!
                return L(key).trimmingCharacters(in: CharacterSet(charactersIn: ":：").union(.whitespaces))
            case .onboarding:
                return L([MenuHotKey.main: "Main menu", .history: "History menu", .snippets: "Snippets menu"][hotKey]!)
            }
        }

        @Test func eachPaneHasItsSize() {
            #expect(Placement.settings.size == CGSize(width: 150, height: 24))
            #expect(Placement.onboarding.size == CGSize(width: 130, height: 24))
        }

        @Test(arguments: Placement.allCases, [kVK_Space, kVK_Return])
        func spaceOrReturnStartsRecording(_ placement: Placement, _ keyCode: Int) {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            harness.bindings.registerAll()
            let history = recorder(placement, .history, on: harness)
            let window = window(placement, [history])
            window.makeFirstResponder(history)
            #expect(!history.isRecording)
            #expect(harness.registrar.held.count == 3)

            history.keyDown(with: Kit.key(keyCode))
            #expect(history.isRecording)
            #expect(harness.registrar.held.isEmpty)
            history.keyDown(with: Kit.key(kVK_Escape))
        }

        @Test(arguments: Placement.allCases)
        func pressActionStartsRecording(_ placement: Placement) {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            let history = recorder(placement, .history, on: harness)
            let window = window(placement, [history])
            #expect(history.accessibilityField.accessibilityPerformPress())
            #expect(history.isRecording)
            #expect(window.firstResponder === history)
        }

        @Test(arguments: Placement.allCases, languages)
        func recorderIsAGroupOfAShortcutButtonWithTheRowLabelAndItsValueAndTheClearButton(
            _ placement: Placement, _ language: DragonLanguage) {
            Kit.inLanguage(language) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                for hotKey in MenuHotKey.allCases {
                    let control = recorder(placement, hotKey, on: harness)
                    #expect(control.accessibilityRole() == .group)
                    #expect(control.accessibilityLabel() == visibleRowLabel(placement, hotKey))
                    let children = (control.accessibilityChildren() ?? []).map { $0 as AnyObject }
                    #expect(children.count == 2)
                    #expect(children.first === control.accessibilityField)
                    #expect(children.last === control.clearButton)

                    let field = control.accessibilityField
                    #expect(field.isAccessibilityElement())
                    #expect(field.accessibilityRole() == .button)
                    #expect(field.accessibilityLabel() == visibleRowLabel(placement, hotKey))
                    #expect(field.accessibilityValue() as? String
                            == KeyComboFormatter.displayString(for: hotKey.defaultCombo))
                    #expect(field.isAccessibilityEnabled())
                }
                let history = recorder(placement, .history, on: harness)
                harness.bindings.clear(.history)
                let expected = language == .en ? "Record Shortcut" : "錄製快速鍵"
                #expect(history.accessibilityField.accessibilityValue() as? String == expected)
                #expect(history.accessibilityChildren()?.count == 1)
            }
        }

        @Test(arguments: Placement.allCases, languages)
        func clearButtonIsClearShortcutAndDisabledUnderTheGuard(_ placement: Placement, _ language: DragonLanguage) {
            Kit.inLanguage(language) {
                let harness = RecorderBindingsHarness(iconInstalled: false)
                let main = recorder(placement, .main, on: harness)
                let history = recorder(placement, .history, on: harness)
                let expected = language == .en ? "Clear Shortcut" : "清除快速鍵"
                for control in [main, history] {
                    #expect(control.clearButton.isAccessibilityElement())
                    #expect(control.clearButton.accessibilityRole() == .button)
                    #expect(control.clearButton.accessibilityLabel() == expected)
                    #expect(control.clearButton.toolTip == expected)
                }
                #expect(!main.clearButton.isAccessibilityEnabled())
                #expect(history.clearButton.isAccessibilityEnabled())
            }
        }

        @Test(arguments: Placement.allCases)
        func tabGoesRecorderThenItsClearButtonThenTheNextRowWithoutRecording(_ placement: Placement) {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            harness.bindings.registerAll()
            let main = recorder(placement, .main, on: harness)
            let history = recorder(placement, .history, on: harness)
            let snippets = recorder(placement, .snippets, on: harness)
            main.nextKeyView = history
            history.nextKeyView = snippets
            let window = window(placement, [main, history, snippets])

            window.makeFirstResponder(main)
            window.selectNextKeyView(nil)
            #expect(window.firstResponder === main.clearButton)
            window.selectNextKeyView(nil)
            #expect(window.firstResponder === history)
            // A cleared row has no ×, so Tab skips straight to the next row.
            harness.bindings.clear(.history)
            #expect(history.clearButton.isHidden)
            window.selectNextKeyView(nil)
            #expect(window.firstResponder === snippets)

            // Focus alone never records and never pauses the hot-keys.
            #expect(![main, history, snippets].contains { $0.isRecording })
            #expect(harness.bindings.isLive(.main) && harness.bindings.isLive(.snippets))
            #expect(harness.registrar.held[.main] == MenuHotKey.main.defaultCombo)
            #expect(harness.registrar.held[.snippets] == MenuHotKey.snippets.defaultCombo)
        }

        @Test(arguments: Placement.allCases, ClearButtonActivation.allCases)
        func activatingTheClearButtonClearsTheRow(_ placement: Placement, _ activation: ClearButtonActivation) {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            harness.bindings.registerAll()
            let history = recorder(placement, .history, on: harness)
            let window = window(placement, [history])
            window.makeFirstResponder(history.clearButton)

            activation.perform(on: history.clearButton)
            #expect(harness.entry(.history) == ["cleared": 1])
            #expect(harness.registrar.held[.history] == nil)
            #expect(history.combo == nil)
            #expect(!history.isRecording)
            #expect(harness.beeps == 0)
        }

        @Test(arguments: Placement.allCases, ClearButtonActivation.allCases)
        func activatingMainsClearButtonUnderTheGuardIsRefused(_ placement: Placement, _ activation: ClearButtonActivation) {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            harness.bindings.registerAll()
            let main = recorder(placement, .main, on: harness)
            let window = window(placement, [main])
            window.makeFirstResponder(main.clearButton)

            activation.perform(on: main.clearButton)
            #expect(harness.beeps == 1)
            #expect(harness.entry(.main) == nil)
            #expect(main.combo == MenuHotKey.main.defaultCombo)
            #expect(harness.registrar.held[.main] == MenuHotKey.main.defaultCombo)
            #expect(!main.isRecording)
        }

        // MARK: What an accessibility client finds from the window

        // PR 175 retest: a client saw each recorder as one button and never
        // the × inside it. These walk down from the window, as a client does.

        /// The three rows in a window as `placement` builds them, Main under
        /// the guard (no icon).
        func threeRows(_ placement: Placement, _ harness: RecorderBindingsHarness)
            -> (rows: [MenuHotKey: ShortcutRecorderControl], window: NSWindow) {
            var rows: [MenuHotKey: ShortcutRecorderControl] = [:]
            for hotKey in MenuHotKey.allCases { rows[hotKey] = recorder(placement, hotKey, on: harness) }
            let window = window(placement, MenuHotKey.allCases.map { rows[$0]! })
            return (rows, window)
        }

        /// The row's rectangle on screen, where its buttons must lie.
        func screenFrame(of view: NSView) -> NSRect {
            view.window!.convertToScreen(view.convert(view.bounds, to: nil))
        }

        func clearLabel(_ language: DragonLanguage) -> String { language == .en ? "Clear Shortcut" : "清除快速鍵" }

        /// The row's "Clear Shortcut" buttons a client finds from the window.
        func clearButtons(in window: NSWindow, row: ShortcutRecorderControl, _ language: DragonLanguage) -> [AXNode] {
            Kit.accessibilityButtons(under: window)
                .filter { $0.label == clearLabel(language) && screenFrame(of: row).contains($0.frame) }
        }

        /// The row's shortcut button a client finds from the window.
        func shortcutButtons(in window: NSWindow, _ placement: Placement, _ hotKey: MenuHotKey) -> [AXNode] {
            Kit.accessibilityButtons(under: window).filter { $0.label == visibleRowLabel(placement, hotKey) }
        }

        @Test(arguments: Placement.allCases, languages)
        func eachRowIsAShortcutButtonAndASeparateClearButton(_ placement: Placement, _ language: DragonLanguage) {
            Kit.inLanguage(language) {
                let harness = RecorderBindingsHarness(iconInstalled: false)
                let (rows, window) = threeRows(placement, harness)
                for hotKey in MenuHotKey.allCases {
                    let shortcut = shortcutButtons(in: window, placement, hotKey)
                    #expect(shortcut.count == 1, "\(hotKey)")
                    #expect(shortcut.first?.value == KeyComboFormatter.displayString(for: hotKey.defaultCombo))
                    #expect(shortcut.first?.isEnabled == true)
                    #expect(shortcut.first?.leadsBack(to: window) == true)

                    let clear = clearButtons(in: window, row: rows[hotKey]!, language)
                    #expect(clear.count == 1, "\(hotKey)")
                    #expect(clear.first?.element !== shortcut.first?.element)
                    #expect(clear.first?.leadsBack(to: window) == true)
                    // Disabled only for Main under the guard.
                    #expect(clear.first?.isEnabled == (hotKey != .main))
                }
                #expect(Kit.accessibilityButtons(under: window).filter { $0.label == clearLabel(language) }.count == 3)
            }
        }

        @Test(arguments: Placement.allCases, languages)
        func pressingTheFoundClearButtonClearsTheRowAndRemovesIt(_ placement: Placement, _ language: DragonLanguage) {
            Kit.inLanguage(language) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                harness.bindings.registerAll()
                let (rows, window) = threeRows(placement, harness)
                let history = rows[.history]!

                #expect(clearButtons(in: window, row: history, language).first?.press() == true)
                #expect(harness.entry(.history) == ["cleared": 1])
                #expect(history.combo == nil)
                #expect(!history.isRecording)
                #expect(harness.beeps == 0)

                // A cleared row has no clear button; its shortcut button reads
                // the placeholder.
                #expect(clearButtons(in: window, row: history, language).isEmpty)
                #expect(Kit.accessibilityButtons(under: window).filter { $0.label == clearLabel(language) }.count == 2)
                #expect(shortcutButtons(in: window, placement, .history).first?.value
                        == (language == .en ? "Record Shortcut" : "錄製快速鍵"))
            }
        }

        @Test(arguments: Placement.allCases)
        func pressingMainsFoundClearButtonUnderTheGuardIsRefused(_ placement: Placement) {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            harness.bindings.registerAll()
            let (rows, window) = threeRows(placement, harness)

            let clear = clearButtons(in: window, row: rows[.main]!, .en)
            #expect(clear.count == 1)
            #expect(clear.first?.isEnabled == false)
            _ = clear.first?.press()
            #expect(harness.beeps == 1)
            #expect(harness.entry(.main) == nil)
            #expect(rows[.main]!.combo == MenuHotKey.main.defaultCombo)
        }

        @Test(arguments: Placement.allCases, languages)
        func pressingTheFoundShortcutButtonRecordsAndItsValueFollowsTheScreen(_ placement: Placement,
                                                                             _ language: DragonLanguage) {
            Kit.inLanguage(language) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let (rows, window) = threeRows(placement, harness)
                let history = rows[.history]!

                #expect(shortcutButtons(in: window, placement, .history).first?.press() == true)
                #expect(history.isRecording)
                #expect(window.firstResponder === history)
                // While recording the value is what the field shows.
                let prompt = language == .en ? "Type shortcut…" : "輸入快速鍵…"
                #expect(history.shownText == prompt)
                #expect(shortcutButtons(in: window, placement, .history).first?.value == prompt)
                history.keyDown(with: Kit.key(kVK_Escape))
                #expect(shortcutButtons(in: window, placement, .history).first?.value
                        == KeyComboFormatter.displayString(for: MenuHotKey.history.defaultCombo))
            }
        }

        @Test(arguments: Placement.allCases)
        func hitTestingTheCrossFindsTheClearButtonAndTheFieldFindsTheShortcutButton(_ placement: Placement) {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let (rows, window) = threeRows(placement, harness)
                let history = rows[.history]!

                let cross = screenFrame(of: history.clearButton)
                let hitCross = window.accessibilityHitTest(NSPoint(x: cross.midX, y: cross.midY)).map(AXNode.init)
                #expect(hitCross?.role == .button)
                #expect(hitCross?.label == "Clear Shortcut")

                let field = screenFrame(of: history)
                let hitField = window.accessibilityHitTest(NSPoint(x: field.minX + 10, y: field.midY)).map(AXNode.init)
                #expect(hitField?.role == .button)
                #expect(hitField?.label == visibleRowLabel(placement, .history))
            }
        }

        /// At the pane's size the × sits inside the field and clear of the
        /// centred text, in both languages.
        @Test(arguments: Placement.allCases, languages)
        func contentFitsThePanesSize(_ placement: Placement, _ language: DragonLanguage) {
            Kit.inLanguage(language) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let history = recorder(placement, .history, on: harness)
                _ = window(placement, [history])
                #expect(history.bounds.size == placement.size)
                #expect(history.bounds.contains(history.clearButton.frame))

                let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
                func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
                // A set combo: centred text must end before the × starts.
                let comboRight = (placement.size.width + width(history.displayText)) / 2
                #expect(comboRight < history.clearButton.frame.minX)
                // Cleared (no ×) and recording prompts fit the field.
                harness.bindings.clear(.history)
                #expect(width(history.displayText) < placement.size.width - 8)
                #expect(width(L("Type shortcut…")) < placement.size.width - 8)
            }
        }
    }
}
