import Testing
import SwiftUI
import Foundation
import Carbon.HIToolbox
import ViewInspector
import DragonKit
@testable import ClipMenu

// Settings › Shortcuts and the General pane's "Status Bar icon style" picker
// (#174, spec 5 reverse picker guard and 9). Every view gets injected bindings
// on a fake registrar and isolated defaults (RecorderBindingsHarness), so
// nothing here touches Carbon, the real menu-bar icon or UserDefaults.standard.
// Inspection is plain `inspect()` (no hosting), as in PreferencesPanesTests.

private let optCmdJ = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))

@Suite(.serialized) @MainActor
struct ShortcutsPaneTests {
    typealias MenuHotKey = MainMenuController.MenuHotKey

    private var footer: String { L("Click a shortcut to change it. Press Delete while recording to clear it.") }
    private var guardCaption: String { L("Needed while the menu bar icon is set to None.") }

    private func hasText(_ view: ShortcutsPreferencesView, _ text: String) -> Bool {
        (try? view.inspect().find(text: text)) != nil
    }

    @Test func threeRowsUseTheSettingsRecorderOnTheInjectedBindings() throws {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        let view = ShortcutsPreferencesView(bindings: harness.bindings)
        for label in [L("Main Menu:"), L("History Menu:"), L("Snippets Menu:")] {
            #expect(hasText(view, label))
        }
        let recorders = try view.inspect().findAll(ShortcutRecorder.self)
        let configured = try recorders.map { try $0.actualView() }
        #expect(configured.map(\.hotKey) == [.main, .history, .snippets])
        #expect(configured.allSatisfy { $0.placement == .settings && $0.bindings === harness.bindings })
        for recorder in recorders {
            let frame = try recorder.fixedFrame()
            #expect(frame.width == 150 && frame.height == 24)
        }
    }

    @Test func footerIsShown() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        #expect(hasText(ShortcutsPreferencesView(bindings: harness.bindings), footer))
    }

    @Test func restoreDefaultsIsDisabledWhileAllThreeAreDefault() throws {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        let view = ShortcutsPreferencesView(bindings: harness.bindings)
        let disabled = try view.inspect().find(button: L("Restore Defaults")).isDisabled()
        #expect(disabled)
    }

    @Test func restoreDefaultsIsEnabledOnceOneDiffersAndPressingItRestores() throws {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        harness.bindings.clear(.history)
        harness.bindings.rebind(.snippets, to: optCmdJ)
        let view = ShortcutsPreferencesView(bindings: harness.bindings)

        let button = try view.inspect().find(button: L("Restore Defaults"))
        let enabled = try !button.isDisabled()
        #expect(enabled)
        try button.tap()
        #expect(harness.entry(.history) == nil)
        #expect(harness.entry(.snippets) == nil)
        #expect(harness.registrar.held[.history] == MenuHotKey.history.defaultCombo)
        #expect(harness.registrar.held[.snippets] == MenuHotKey.snippets.defaultCombo)
        let disabledAfter = try view.inspect().find(button: L("Restore Defaults")).isDisabled()
        #expect(disabledAfter)
    }

    @Test func guardCaptionSitsUnderTheMainMenuLabelWhileTheIconIsAbsent() throws {
        let harness = RecorderBindingsHarness(iconInstalled: false)
        let view = ShortcutsPreferencesView(bindings: harness.bindings)
        let mainRow = try view.inspect().find(ViewType.LabeledContent.self, containing: L("Main Menu:"))
        #expect(throws: Never.self) { try mainRow.find(text: guardCaption) }
        // Only under Main.
        let captions = try view.inspect().findAll(ViewType.Text.self).filter { (try? $0.string()) == guardCaption }
        #expect(captions.count == 1)
    }

    @Test func guardCaptionIsHiddenWhileTheIconIsShown() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        #expect(!hasText(ShortcutsPreferencesView(bindings: harness.bindings), guardCaption))
    }

    @Test func guardCaptionShowsOnceNoneIsChosenInTheSession() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        let view = ShortcutsPreferencesView(bindings: harness.bindings)
        #expect(harness.bindings.setIconPreferenceShown(false))
        #expect(hasText(view, guardCaption))
    }

    @Test func guardCaptionGoesAwayWhenTheIconIsInstalled() {
        let harness = RecorderBindingsHarness(iconInstalled: false)
        harness.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        harness.bindings.registerAll()
        let view = ShortcutsPreferencesView(bindings: harness.bindings)
        #expect(hasText(view, guardCaption))
        #expect(harness.bindings.setIconPreferenceShown(true))
        #expect(harness.installs == 1)
        #expect(!hasText(view, guardCaption))
    }
}

// MARK: - General pane: Status Bar icon style

@Suite(.serialized) @MainActor
struct StatusIconStyleTests {
    typealias MenuHotKey = MainMenuController.MenuHotKey

    private var refusal: String { L("The Main Menu shortcut is needed while the menu bar icon is set to None.") }

    // MARK: The seam

    @Test func noneIsRefusedWhileMainIsCleared() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        #expect(harness.bindings.clear(.main) == .cleared)
        let choice = StatusIconStyleChoice(bindings: harness.bindings)
        #expect(choice.selection == 1)
        #expect(!choice.showsRefusal)

        choice.selection = 0
        #expect(choice.selection == 1)
        #expect(choice.showsRefusal)
        #expect(harness.showStatusItem == nil)
    }

    @Test func noneIsRefusedWhileMainFailedToRegister() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.registrar.refused = [MenuHotKey.main.defaultCombo]
        harness.bindings.registerAll()
        #expect(harness.bindings.currentCombo(for: .main) == MenuHotKey.main.defaultCombo)
        let choice = StatusIconStyleChoice(bindings: harness.bindings)

        choice.selection = 0
        #expect(choice.selection == 1)
        #expect(choice.showsRefusal)
        #expect(harness.showStatusItem == nil)
    }

    @Test func noneIsAcceptedWhileMainIsLive() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        let choice = StatusIconStyleChoice(bindings: harness.bindings)

        choice.selection = 0
        #expect(choice.selection == 0)
        #expect(!choice.showsRefusal)
        #expect(harness.showStatusItem == 0)
        // None applies at the next launch: the icon stays this session.
        #expect(harness.iconInstalled)
    }

    @Test func showInstallsTheIconAtOnce() {
        let harness = RecorderBindingsHarness(iconInstalled: false)
        harness.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        harness.bindings.registerAll()
        let choice = StatusIconStyleChoice(bindings: harness.bindings)
        #expect(choice.selection == 0)

        choice.selection = 1
        #expect(choice.selection == 1)
        #expect(harness.installs == 1)
        #expect(harness.iconInstalled)
        #expect(harness.showStatusItem == 1)
    }

    @Test func theReasonGoesAwayOnceMainIsLiveOrShowIsChosen() {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        harness.bindings.clear(.main)
        let choice = StatusIconStyleChoice(bindings: harness.bindings)
        choice.selection = 0
        #expect(choice.showsRefusal)
        choice.selection = 1
        #expect(!choice.showsRefusal)

        choice.selection = 0
        #expect(choice.showsRefusal)
        harness.bindings.rebind(.main, to: optCmdJ)
        #expect(!choice.showsRefusal)
    }

    // MARK: The pane

    private func iconPicker(_ view: GeneralPreferencesView) throws -> InspectableView<ViewType.Picker> {
        try view.inspect().find(ViewType.Picker.self, containing: L("Status Bar icon style:"))
    }

    private func hasText(_ view: GeneralPreferencesView, _ text: String) -> Bool {
        (try? view.inspect().find(text: text)) != nil
    }

    @Test func choosingNoneWhileMainIsClearedStaysOnShowAndSaysWhy() throws {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        harness.bindings.clear(.main)
        let view = GeneralPreferencesView(hotKeyBindings: harness.bindings)
        #expect(!hasText(view, refusal))

        try iconPicker(view).select(value: 0)
        let selected = try iconPicker(view).selectedValue(Int.self)
        #expect(selected == 1)
        #expect(hasText(view, refusal))
        #expect(harness.showStatusItem == nil)
    }

    @Test func choosingNoneWhileMainIsLiveIsAccepted() throws {
        let harness = RecorderBindingsHarness(iconInstalled: true)
        harness.bindings.registerAll()
        let view = GeneralPreferencesView(hotKeyBindings: harness.bindings)

        try iconPicker(view).select(value: 0)
        let selected = try iconPicker(view).selectedValue(Int.self)
        #expect(selected == 0)
        #expect(!hasText(view, refusal))
        #expect(harness.showStatusItem == 0)
    }

    @Test func choosingShowPutsTheIconInTheMenuBarAtOnce() throws {
        let harness = RecorderBindingsHarness(iconInstalled: false)
        harness.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        harness.bindings.registerAll()
        let view = GeneralPreferencesView(hotKeyBindings: harness.bindings)
        let before = try iconPicker(view).selectedValue(Int.self)
        #expect(before == 0)

        try iconPicker(view).select(value: 1)
        #expect(harness.installs == 1)
        #expect(harness.showStatusItem == 1)
        let after = try iconPicker(view).selectedValue(Int.self)
        #expect(after == 1)
    }
}
