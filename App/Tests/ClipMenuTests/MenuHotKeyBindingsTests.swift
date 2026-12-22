import Testing
import Foundation
import Carbon.HIToolbox
@testable import ClipMenu

// Behaviour of the menu hot-key bindings (#174): storage and fallback, the
// cleared sentinel, the conflict rule, clear and rebind, and the Main Menu guard.
// Each test gets its own UserDefaults suite and a fake registrar, so nothing here
// touches Carbon or the real `hotKeys` preference.

/// Records what would be live in Carbon. A combo already held by another row, or
/// one listed in `refused`, fails to register, as Carbon does.
@MainActor
final class FakeHotKeyRegistrar: MenuHotKeyRegistrar {
    private(set) var held: [MainMenuController.MenuHotKey: HotKeyCenter.Combo] = [:]
    private(set) var log: [String] = []
    var refused: Set<HotKeyCenter.Combo> = []

    func register(_ combo: HotKeyCenter.Combo, for hotKey: MainMenuController.MenuHotKey) -> Bool {
        log.append("register \(hotKey.rawValue)")
        let heldElsewhere = held.contains { $0.key != hotKey && $0.value == combo }
        guard !refused.contains(combo), !heldElsewhere else { return false }
        held[hotKey] = combo
        return true
    }

    func unregister(_ hotKey: MainMenuController.MenuHotKey) {
        log.append("unregister \(hotKey.rawValue)")
        held[hotKey] = nil
    }
}

@MainActor
private final class Harness {
    let suite = "MenuHotKeyBindingsTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let registrar = FakeHotKeyRegistrar()
    var iconInstalled = true
    lazy var bindings = makeBindings()

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    func makeBindings() -> MenuHotKeyBindings {
        MenuHotKeyBindings(
            registrar: registrar,
            defaults: defaults,
            wayIn: .init(isIconVisible: { [unowned self] in self.iconInstalled },
                         revealIcon: { [unowned self] in self.iconInstalled }))
    }

    func store(_ entries: [String: Any]) {
        defaults.set(entries, forKey: PreferenceKeys.hotKeys)
    }

    func entry(_ hotKey: MainMenuController.MenuHotKey) -> [String: Int]? {
        defaults.dictionary(forKey: PreferenceKeys.hotKeys)?[hotKey.rawValue] as? [String: Int]
    }
}

private let cmdK = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey))
private let cmdJ = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))

@Suite @MainActor
struct MenuHotKeyBindingsTests {

    // MARK: 1. Storage and fallback

    @Test func missingEntryGivesTheDefault() {
        let h = Harness()
        for hotKey in MainMenuController.MenuHotKey.allCases {
            #expect(h.bindings.currentCombo(for: hotKey) == hotKey.defaultCombo)
        }
    }

    @Test func storedComboGivesThatCombo() {
        let h = Harness()
        h.store(["HistoryMenu": ["keyCode": 40, "modifiers": 4352]])
        #expect(h.bindings.currentCombo(for: .history) == HotKeyCenter.Combo(keyCode: 40, modifiers: 4352))
        #expect(h.bindings.currentCombo(for: .main) == MainMenuController.MenuHotKey.main.defaultCombo)
    }

    @Test func clearedSentinelGivesCleared() {
        let h = Harness()
        h.store(["SnippetsMenu": ["cleared": 1]])
        #expect(h.bindings.currentCombo(for: .snippets) == nil)
        #expect(h.bindings.isCleared(.snippets))
    }

    @Test func unreadableEntryGivesTheDefault() {
        let h = Harness()
        for entry: Any in ["junk", ["keyCode": "9", "modifiers": 768], ["keyCode": 9], ["other": 1], 42] {
            h.store(["HistoryMenu": entry])
            #expect(h.bindings.currentCombo(for: .history) == MainMenuController.MenuHotKey.history.defaultCombo)
        }
    }

    @Test func dictionaryWrittenBy2_24_7ReadsBackUnchanged() {
        let h = Harness()
        let legacy: [String: Any] = [
            "ClipMenu": ["keyCode": 9, "modifiers": 6912],
            "HistoryMenu": ["keyCode": 40, "modifiers": 4352],
            "SnippetsMenu": ["keyCode": 11, "modifiers": 768],
        ]
        h.store(legacy)
        #expect(h.bindings.currentCombo(for: .main) == HotKeyCenter.Combo(keyCode: 9, modifiers: 6912))
        #expect(h.bindings.currentCombo(for: .history) == HotKeyCenter.Combo(keyCode: 40, modifiers: 4352))
        #expect(h.bindings.currentCombo(for: .snippets) == HotKeyCenter.Combo(keyCode: 11, modifiers: 768))
    }

    // MARK: 2. Survives restart

    @Test func clearedRowStaysClearedAfterRelaunch() {
        let h = Harness()
        #expect(h.bindings.clear(.history) == .cleared)
        let relaunched = h.makeBindings()
        #expect(relaunched.currentCombo(for: .history) == nil)
        relaunched.registerAll()
        #expect(h.registrar.held[.history] == nil)
        #expect(!relaunched.isLive(.history))
    }

    // MARK: 3. Conflict rule

    @Test func twoClearedShortcutsDoNotConflict() {
        let lookup: (MainMenuController.MenuHotKey) -> HotKeyCenter.Combo? = { _ in nil }
        #expect(MenuHotKeyBindings.conflictingHotKey(for: nil, excluding: .history, current: lookup) == nil)
    }

    @Test func comboNeverConflictsWithAClearedShortcut() {
        let combo = MainMenuController.MenuHotKey.main.defaultCombo
        let conflict = MenuHotKeyBindings.conflictingHotKey(for: combo, excluding: .history) { hotKey in
            hotKey == .main ? nil : hotKey.defaultCombo
        }
        #expect(conflict == nil)
    }

    @Test func clearingTwoRowsSucceeds() {
        let h = Harness()
        #expect(h.bindings.clear(.history) == .cleared)
        #expect(h.bindings.clear(.snippets) == .cleared)
        #expect(h.bindings.rebind(.history, to: cmdK) == .bound)
    }

    // MARK: 4. Clear and rebind

    @Test func clearingHistoryStoresTheSentinelAndReleasesIt() {
        let h = Harness()
        h.bindings.registerAll()
        #expect(h.registrar.held[.history] != nil)

        #expect(h.bindings.clear(.history) == .cleared)
        #expect(h.entry(.history) == ["cleared": 1])
        #expect(h.registrar.held[.history] == nil)
        #expect(!h.bindings.isLive(.history))
        #expect(h.bindings.isLive(.main))
    }

    @Test func rebindingAClearedRowStoresTheCombo() {
        let h = Harness()
        h.store(["HistoryMenu": ["cleared": 1]])
        h.bindings.registerAll()

        #expect(h.bindings.rebind(.history, to: cmdK) == .bound)
        #expect(h.entry(.history) == ["keyCode": Int(cmdK.keyCode), "modifiers": Int(cmdK.modifiers)])
        #expect(h.registrar.held[.history] == cmdK)
        #expect(h.bindings.isLive(.history))
    }

    @Test func failedRegistrationOnAClearedRowReturnsItToCleared() {
        let h = Harness()
        h.store(["HistoryMenu": ["cleared": 1]])
        h.bindings.registerAll()
        h.registrar.refused = [cmdK]

        #expect(h.bindings.rebind(.history, to: cmdK) == .registrationFailed)
        #expect(h.entry(.history) == ["cleared": 1])
        #expect(h.bindings.currentCombo(for: .history) == nil)
        #expect(!h.bindings.isLive(.history))
    }

    @Test func failedRebindKeepsThePreviousComboLive() {
        let h = Harness()
        h.bindings.registerAll()
        h.registrar.refused = [cmdK]

        #expect(h.bindings.rebind(.main, to: cmdK) == .registrationFailed)
        #expect(h.bindings.currentCombo(for: .main) == MainMenuController.MenuHotKey.main.defaultCombo)
        #expect(h.registrar.held[.main] == MainMenuController.MenuHotKey.main.defaultCombo)
        #expect(h.bindings.isLive(.main))
    }

    @Test func rebindOnMainRegistersTheNewComboBeforeReleasingTheOld() {
        let h = Harness()
        h.iconInstalled = false
        h.bindings.registerAll()
        let before = h.registrar.log.count

        #expect(h.bindings.rebind(.main, to: cmdK) == .bound)
        #expect(Array(h.registrar.log[before...]).first == "register ClipMenu")
        #expect(!h.registrar.log[before...].contains("unregister ClipMenu"))
        #expect(h.registrar.held[.main] == cmdK)
    }

    @Test func rebindRejectsComboBoundToAnotherRow() {
        let h = Harness()
        #expect(h.bindings.rebind(.history, to: MainMenuController.MenuHotKey.main.defaultCombo) == .conflict(.main))
    }

    @Test func clearedRowsRegisterNothingWhenSuspensionEnds() {
        let h = Harness()
        h.store(["SnippetsMenu": ["cleared": 1]])
        h.bindings.registerAll()
        h.bindings.setSuspended(true)
        #expect(h.registrar.held.isEmpty)
        #expect(!h.bindings.isLive(.main))

        h.bindings.setSuspended(false)
        #expect(h.bindings.isLive(.main))
        #expect(h.bindings.isLive(.history))
        #expect(!h.bindings.isLive(.snippets))
        #expect(h.registrar.held[.snippets] == nil)
    }

    @Test func liveStateReportsAFailedRegistration() {
        let h = Harness()
        h.registrar.refused = [MainMenuController.MenuHotKey.main.defaultCombo]
        h.bindings.registerAll()
        #expect(!h.bindings.isLive(.main))
        #expect(h.bindings.isLive(.history))
    }

    @Test func changesPostTheChangeNotification() {
        let h = Harness()
        var posts = 0
        let token = NotificationCenter.default.addObserver(
            forName: MenuHotKeyBindings.didChangeNotification, object: h.bindings, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        _ = h.bindings.clear(.history)
        _ = h.bindings.rebind(.history, to: cmdJ)
        #expect(posts == 2)
    }

    @Test func postedFeedbackIsDeliveredOnceToItsRowAndPane() {
        let h = Harness()
        let log = FeedbackLog(h.bindings)
        h.bindings.postFeedback(.alreadyUsedBy(.main), for: .history, origin: .onboarding)
        h.bindings.changed()
        #expect(log.feedback(for: .snippets, origin: .onboarding) == nil)
        #expect(log.feedback(for: .history, origin: .settings) == nil)
        #expect(log.feedback(for: .history, origin: .onboarding) == .alreadyUsedBy(.main))
    }

    // MARK: 5. Main guard (way-in invariant)

    @Test func mainIsRequiredWhenTheIconIsMissingOrSetToNone() {
        #expect(MainMenuGuard.isMainRequired(iconInstalled: false, iconPreferenceShown: true))
        #expect(MainMenuGuard.isMainRequired(iconInstalled: true, iconPreferenceShown: false))
        #expect(MainMenuGuard.isMainRequired(iconInstalled: false, iconPreferenceShown: false))
        #expect(!MainMenuGuard.isMainRequired(iconInstalled: true, iconPreferenceShown: true))
    }

    @Test func clearingMainIsRefusedWhileTheIconIsNotInstalled() {
        let h = Harness()
        h.iconInstalled = false
        h.bindings.registerAll()

        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
        #expect(h.entry(.main) == nil)
        #expect(h.bindings.isLive(.main))
    }

    @Test func clearingMainSucceedsWithTheIconInstalledAndShown() {
        let h = Harness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.registerAll()

        #expect(h.bindings.clear(.main) == .cleared)
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(!h.bindings.isLive(.main))
    }

    @Test func clearingMainIsRefusedAfterNoneIsChosenInSession() {
        let h = Harness()
        h.bindings.registerAll()
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)

        #expect(h.bindings.isMainRequired)
        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
        #expect(h.entry(.main) == nil)
    }

    // MARK: 6b. Validation

    @Test func outOfRangeOrWrongBitEntriesReadAsTheDefaultWithoutTrapping() {
        let h = Harness()
        let bad: [[String: Any]] = [
            ["keyCode": -1, "modifiers": 768],
            ["keyCode": 128, "modifiers": 768],
            ["keyCode": Int(UInt32.max) + 1, "modifiers": 768],
            ["keyCode": 9, "modifiers": -768],
            ["keyCode": 9, "modifiers": Int(UInt32.max) + 1],
            ["keyCode": 9, "modifiers": 768 | 1],         // a non-modifier bit
            ["keyCode": 9, "modifiers": Int(alphaLock) | 256],
            ["keyCode": 9, "modifiers": 0],
            ["cleared": 0],
            ["cleared": 2],
            ["cleared": -1],
        ]
        for entry in bad {
            h.store(["ClipMenu": entry])
            #expect(h.bindings.currentCombo(for: .main) == MainMenuController.MenuHotKey.main.defaultCombo,
                    "\(entry)")
        }
    }

    @Test func validationIsAPureFunctionOverARawEntry() {
        #expect(MenuHotKeyBindings.validatedEntry(nil) == .unset)
        #expect(MenuHotKeyBindings.validatedEntry(["cleared": 1]) == .cleared)
        #expect(MenuHotKeyBindings.validatedEntry(["keyCode": 127, "modifiers": 6912])
                == .combo(.init(keyCode: 127, modifiers: 6912)))
        #expect(MenuHotKeyBindings.validatedEntry(["keyCode": 128, "modifiers": 6912]) == .unset)
        #expect(MenuHotKeyBindings.validatedEntry("x") == .unset)
    }

    @Test func bindingResolvesFromAWholeHotKeysDictionary() {
        let dict: [String: Any] = ["HistoryMenu": ["cleared": 1], "SnippetsMenu": ["keyCode": 999, "modifiers": 768]]
        #expect(MenuHotKeyBindings.binding(for: .history, in: dict) == nil)
        #expect(MenuHotKeyBindings.binding(for: .snippets, in: dict) == MainMenuController.MenuHotKey.snippets.defaultCombo)
        #expect(MenuHotKeyBindings.binding(for: .main, in: nil) == MainMenuController.MenuHotKey.main.defaultCombo)
    }
}
