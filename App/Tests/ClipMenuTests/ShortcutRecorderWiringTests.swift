import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
import DragonKit
@testable import ClipMenu

// The recorder wired to a real MenuHotKeyBindings on a fake registrar (#174,
// spec 6c, 7 and 7a): what the control does to the stored and live bindings.
// Nested in the `.serialized` ShortcutRecorderViewCoverageTests, as the combo
// display reads the keyboard layout (TIS).

/// A registrar that holds combos in memory. Named apart from the bindings
/// tests' fake so both files compile together.
@MainActor
final class RecorderFakeRegistrar: MenuHotKeyRegistrar {
    private(set) var held: [MainMenuController.MenuHotKey: HotKeyCenter.Combo] = [:]
    var refused: Set<HotKeyCenter.Combo> = []

    func register(_ combo: HotKeyCenter.Combo, for hotKey: MainMenuController.MenuHotKey) -> Bool {
        let heldElsewhere = held.contains { $0.key != hotKey && $0.value == combo }
        guard !refused.contains(combo), !heldElsewhere else { return false }
        held[hotKey] = combo
        return true
    }

    func unregister(_ hotKey: MainMenuController.MenuHotKey) { held[hotKey] = nil }
}

/// Where the menu-bar icon starts: never created, created but hidden (dragged
/// out of the menu bar, or restored hidden by AppKit), or visible.
enum IconState: CaseIterable, CustomStringConvertible {
    case absent, retainedHidden, visible
    var description: String {
        switch self {
        case .absent: "absent"
        case .retainedHidden: "retainedHidden"
        case .visible: "visible"
        }
    }
}

/// Bindings on isolated defaults and a fake registrar, wired through the app's
/// own `StatusItemController.connect` to a real controller on fake status
/// items. Every reveal the bindings ask for counts in `installs`. Reusable from
/// pane level tests.
@MainActor
final class RecorderBindingsHarness {
    let suite = "ShortcutRecorderWiringTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let registrar = RecorderFakeRegistrar()
    let bar = FakeStatusBar()
    /// Held by the bindings' gateway too, so a control still recording when a
    /// test ends reaches a live controller after the harness is gone.
    let statusItems: StatusItemController
    let bindings: MenuHotKeyBindings
    private(set) var installs = 0

    /// The stored "Status Bar icon style": 0 None, 1 Show, nil never set.
    var showStatusItem: Int? { defaults.object(forKey: PreferenceKeys.showStatusItem) as? Int }

    /// The icon is in the menu bar and visible. Setting true reveals it; setting
    /// false is the user dragging it out.
    var iconInstalled: Bool {
        get { statusItems.isVisible }
        set { if newValue { statusItems.install(menu: NSMenu()) } else { bar.item?.userHides() } }
    }

    init(icon: IconState) {
        defaults = UserDefaults(suiteName: suite)!
        statusItems = bar.controller()
        // The starting icon is set before wiring, as it was before this session.
        if icon != .absent { statusItems.install(menu: NSMenu()) }
        if icon == .retainedHidden { bar.item?.userHides() }
        bindings = MenuHotKeyBindings(registrar: registrar, defaults: defaults)
        statusItems.connect(to: bindings, menu: { NSMenu() })
        let reveal = bindings.wayIn.revealIcon
        bindings.wayIn.revealIcon = { [weak self] in
            self?.installs += 1
            return reveal()
        }
    }

    convenience init(iconInstalled: Bool) {
        self.init(icon: iconInstalled ? .visible : .absent)
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    /// A control wired to these bindings as `placement`'s pane wires it, its
    /// beeps counted in `beeps`.
    func control(for hotKey: MainMenuController.MenuHotKey, rowLabel: String? = nil,
                 placement: ShortcutRecorderPlacement = .settings) -> ShortcutRecorderControl {
        let control = ShortcutRecorderControl(combo: nil)
        control.wire(to: bindings, hotKey: hotKey, rowLabel: rowLabel, placement: placement)
        control.beep = { [weak self] in self?.beeps += 1 }
        return control
    }

    var beeps = 0

    func entry(_ hotKey: MainMenuController.MenuHotKey) -> [String: Int]? {
        defaults.dictionary(forKey: PreferenceKeys.hotKeys)?[hotKey.rawValue] as? [String: Int]
    }
}

private let optCmdJ = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))

extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct RecorderWiringTests {
        typealias Kit = ShortcutRecorderTestKit
        typealias MenuHotKey = MainMenuController.MenuHotKey

        @Test func wiredControlShowsTheStoredBindingAndRowLabel() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let main = harness.control(for: .main)
                let history = harness.control(for: .history)
                let snippets = harness.control(for: .snippets)
                #expect(main.combo == MenuHotKey.main.defaultCombo)
                #expect(main.accessibilityLabel() == "Main Menu")
                #expect(history.accessibilityLabel() == "History Menu")
                #expect(snippets.accessibilityLabel() == "Snippets Menu")
                #expect(harness.control(for: .main, rowLabel: "Custom").accessibilityLabel() == "Custom")
            }
        }

        // MARK: Recording suspension (6c)

        @Test(arguments: RecordingExit.allCases)
        func everyExitBringsMainBackWithTheIconAbsent(_ exit: RecordingExit) {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            harness.bindings.registerAll()
            let history = harness.control(for: .history)
            let window = Kit.window(hosting: [history])
            #expect(harness.registrar.held.count == 3)

            history.mouseDown(with: Kit.mouseDown())
            // (b) every hot-key is released while capturing.
            #expect(history.isRecording)
            #expect(harness.registrar.held.isEmpty)
            #expect(MenuHotKey.allCases.allSatisfy { !harness.bindings.isLive($0) })

            exit.perform(on: history, in: window)
            // (a) Main re-registers and is live again.
            #expect(!history.isRecording)
            #expect(harness.bindings.isLive(.main))
            #expect(harness.registrar.held[.main] == MenuHotKey.main.defaultCombo)
            #expect(harness.iconInstalled == false)
        }

        @Test func tabFocusWithoutActivationDoesNotSuspendHotKeys() {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            harness.bindings.registerAll()
            let main = harness.control(for: .main)
            let history = harness.control(for: .history)
            main.nextKeyView = history
            let window = Kit.window(hosting: [main, history])

            window.makeFirstResponder(main)
            window.selectNextKeyView(nil)
            window.selectNextKeyView(nil)
            #expect(window.firstResponder === history)
            #expect(!main.isRecording && !history.isRecording)
            #expect(harness.registrar.held.count == 3)
        }

        // MARK: Clearing through the bindings

        @Test func clearButtonClearsTheStoredBindingAndReleasesIt() {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            harness.bindings.registerAll()
            let history = harness.control(for: .history)
            _ = Kit.window(hosting: [history])
            Kit.click(history.clearButton)
            #expect(harness.entry(.history) == ["cleared": 1])
            #expect(harness.registrar.held[.history] == nil)
            #expect(history.combo == nil)
            #expect(history.clearButton.isHidden)
            #expect(harness.beeps == 0)
        }

        @Test func deleteWhileRecordingClearsTheStoredBinding() {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            harness.bindings.registerAll()
            let snippets = harness.control(for: .snippets)
            _ = Kit.window(hosting: [snippets])
            snippets.mouseDown(with: Kit.mouseDown())
            snippets.keyDown(with: Kit.key(kVK_ForwardDelete))
            #expect(harness.entry(.snippets) == ["cleared": 1])
            #expect(harness.registrar.held[.snippets] == nil)
            #expect(harness.registrar.held[.main] != nil)
            #expect(!snippets.isRecording)
        }

        @Test func mainCannotBeClearedWhileTheIconIsAbsent() {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            harness.bindings.registerAll()
            let main = harness.control(for: .main)
            _ = Kit.window(hosting: [main])
            #expect(!main.clearButton.isHidden)
            #expect(!main.clearButton.isAccessibilityEnabled())

            Kit.click(main.clearButton)
            #expect(main.clearButton.accessibilityPerformPress())
            main.clearButton.keyDown(with: Kit.key(kVK_Space, [], " "))
            main.mouseDown(with: Kit.mouseDown())
            main.keyDown(with: Kit.key(kVK_Delete))
            #expect(harness.beeps == 4)
            #expect(harness.entry(.main) == nil)
            #expect(main.combo == MenuHotKey.main.defaultCombo)
            #expect(main.isRecording)

            main.keyDown(with: Kit.key(kVK_Escape))
            #expect(harness.bindings.isLive(.main))
        }

        @Test func guardStateFollowsTheIconLive() {
            let harness = RecorderBindingsHarness(iconInstalled: false)
            let main = harness.control(for: .main)
            let history = harness.control(for: .history)
            #expect(!main.clearButton.isAccessibilityEnabled())
            #expect(history.clearButton.isAccessibilityEnabled())
            harness.iconInstalled = true
            #expect(main.clearButton.isAccessibilityEnabled())
        }

        // MARK: Following the bindings

        @Test func controlFollowsBindingChangesMadeElsewhere() {
            let harness = RecorderBindingsHarness(iconInstalled: true)
            let history = harness.control(for: .history)
            harness.bindings.clear(.history)
            #expect(history.combo == nil)
            #expect(history.clearButton.isHidden)
            harness.bindings.rebind(.history, to: optCmdJ)
            #expect(history.combo == optCmdJ)
            #expect(!history.clearButton.isHidden)
        }

        @Test func postedFeedbackShowsInTheRowOnly() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let history = harness.control(for: .history)
                let main = harness.control(for: .main)
                harness.bindings.postFeedback(.alreadyUsedBy(.main), for: .history)
                #expect(history.shownText == "Already used by Main menu")
                #expect(main.shownText == main.displayText)
            }
        }

        @Test func aClearedRowThatFailsToRecordStaysCleared() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                harness.bindings.clear(.history)
                harness.registrar.refused = [optCmdJ]
                let history = harness.control(for: .history)
                _ = Kit.window(hosting: [history])
                history.mouseDown(with: Kit.mouseDown())
                history.keyDown(with: Kit.key(kVK_ANSI_J, [.command, .option], "j"))
                #expect(harness.beeps == 1)
                #expect(history.combo == nil)
                #expect(harness.entry(.history) == ["cleared": 1])
                #expect(history.shownText == "Shortcut unavailable")
            }
        }

        @Test func rowLabelReadsInTraditionalChinese() {
            Kit.inLanguage(.zhHant) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                #expect(harness.control(for: .main).accessibilityLabel() == "主選單")
            }
        }
    }
}
