import Testing
import Foundation
import Carbon.HIToolbox
@testable import ClipMenu

// Restore Defaults (#174, Testing Decisions 6): the reset order, its failure
// cases and the swapped rows, observed through what is stored in `hotKeys`, what
// is live in the fake registrar and the feedback each row gets.

@MainActor
final class WayInHarness {
    let suite = "MenuHotKeyWayInTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let registrar = FakeHotKeyRegistrar()
    var iconInstalled = true
    private(set) var installs = 0
    lazy var bindings = MenuHotKeyBindings(
        registrar: registrar,
        defaults: defaults,
        wayIn: .init(isIconVisible: { [unowned self] in self.iconInstalled },
                     revealIcon: { [unowned self] in self.installs += 1; self.iconInstalled = true; return true }))

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    func store(_ entries: [String: Any]) {
        defaults.set(entries, forKey: PreferenceKeys.hotKeys)
    }

    func entry(_ hotKey: MainMenuController.MenuHotKey) -> [String: Int]? {
        defaults.dictionary(forKey: PreferenceKeys.hotKeys)?[hotKey.rawValue] as? [String: Int]
    }

    var showStatusItem: Int? { defaults.object(forKey: PreferenceKeys.showStatusItem) as? Int }

    /// No two rows hold the same combo, stored or live.
    var noComboDoubled: Bool {
        let stored = MainMenuController.MenuHotKey.allCases.compactMap { bindings.currentCombo(for: $0) }
        let live = Array(registrar.held.values)
        return Set(stored).count == stored.count && Set(live).count == live.count
    }
}

/// Combos shared by the way-in test files.
enum HK {
    static let main = MainMenuController.MenuHotKey.main.defaultCombo         // ⇧⌘V
    static let history = MainMenuController.MenuHotKey.history.defaultCombo   // ⌃⌘V
    static let snippets = MainMenuController.MenuHotKey.snippets.defaultCombo // ⇧⌘B
    static let altK = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | optionKey))
    static let altJ = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey))

    static func plist(_ combo: HotKeyCenter.Combo) -> [String: Int] {
        ["keyCode": Int(combo.keyCode), "modifiers": Int(combo.modifiers)]
    }
}

@Suite @MainActor
struct MenuHotKeyRestoreDefaultsTests {

    @Test func restoreDefaultsRemovesAllThreeEntries() {
        let h = WayInHarness()
        h.store(["ClipMenu": HK.plist(HK.altK), "HistoryMenu": ["cleared": 1], "SnippetsMenu": HK.plist(HK.altJ)])
        h.bindings.registerAll()

        #expect(h.bindings.restoreDefaults())
        #expect(h.defaults.dictionary(forKey: PreferenceKeys.hotKeys)?.isEmpty ?? true)
        #expect(h.registrar.held == [.main: HK.main, .history: HK.history, .snippets: HK.snippets])
        #expect(h.bindings.isAtDefaults)
    }

    @Test func restoreDefaultsReportsNoChangeWhenAllThreeAreDefault() {
        let h = WayInHarness()
        #expect(h.bindings.isAtDefaults)
        h.store(["ClipMenu": HK.plist(HK.main), "HistoryMenu": HK.plist(HK.history)])
        #expect(h.bindings.isAtDefaults)
        h.bindings.registerAll()
        let before = h.registrar.log

        #expect(!h.bindings.restoreDefaults())
        #expect(h.registrar.log == before)
        #expect(h.entry(.main) == HK.plist(HK.main))

        h.store(["SnippetsMenu": ["cleared": 1]])
        #expect(!h.bindings.isAtDefaults)
    }

    @Test func swappedRowsResetWithoutCollidingWithThemselves() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.store(["ClipMenu": HK.plist(HK.history), "HistoryMenu": HK.plist(HK.main)])
        h.bindings.registerAll()
        #expect(h.registrar.held == [.main: HK.history, .history: HK.main, .snippets: HK.snippets])
        let before = h.registrar.log.count

        #expect(h.bindings.restoreDefaults())
        #expect(Array(h.registrar.log[before...]) == [
            "unregister HistoryMenu", "unregister SnippetsMenu",
            "register ClipMenu", "register HistoryMenu", "register SnippetsMenu",
        ])
        #expect(h.registrar.held == [.main: HK.main, .history: HK.history, .snippets: HK.snippets])
        #expect(h.bindings.isAtDefaults)
        #expect(h.bindings.takeFeedback(for: .main) == nil)
        #expect(h.bindings.takeFeedback(for: .history) == nil)
        #expect(h.bindings.takeFeedback(for: .snippets) == nil)
        #expect(h.noComboDoubled)
    }

    @Test func mainKeepsItsLiveComboWhenItsDefaultFails() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.store(["ClipMenu": HK.plist(HK.altK)])
        h.bindings.registerAll()
        h.registrar.refused = [HK.main]

        #expect(h.bindings.restoreDefaults())
        #expect(h.registrar.held[.main] == HK.altK)
        #expect(h.bindings.liveCombo(for: .main) == HK.altK)
        #expect(h.entry(.main) == HK.plist(HK.altK))
        #expect(!h.bindings.isCleared(.main))
        #expect(h.bindings.takeFeedback(for: .main) == .unavailable)
        #expect(h.registrar.held[.history] == HK.history)
        #expect(h.registrar.held[.snippets] == HK.snippets)
        #expect(h.installs == 0)
    }

    @Test func historyIsClearedWhenItsDefaultFails() {
        let h = WayInHarness()
        h.store(["HistoryMenu": HK.plist(HK.altK)])
        h.bindings.registerAll()
        h.registrar.refused = [HK.history]

        #expect(h.bindings.restoreDefaults())
        #expect(h.entry(.history) == ["cleared": 1])
        #expect(h.bindings.isCleared(.history))
        #expect(!h.bindings.isLive(.history))
        #expect(h.registrar.held[.history] == nil)
        #expect(h.bindings.takeFeedback(for: .history) == .unavailable)
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.registrar.held[.snippets] == HK.snippets)
        #expect(h.noComboDoubled)
    }

    @Test func swappedRowsWithMainsDefaultFailingLeaveHistoryCleared() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.store(["ClipMenu": HK.plist(HK.history), "HistoryMenu": HK.plist(HK.main)])
        h.bindings.registerAll()
        h.registrar.refused = [HK.main]   // another app takes ⇧⌘V once History lets go

        #expect(h.bindings.restoreDefaults())
        #expect(h.registrar.held[.main] == HK.history)
        #expect(h.bindings.isLive(.main))
        #expect(h.entry(.main) == HK.plist(HK.history))
        #expect(h.bindings.takeFeedback(for: .main) == .unavailable)

        #expect(h.entry(.history) == ["cleared": 1])
        #expect(!h.bindings.isLive(.history))
        #expect(h.bindings.takeFeedback(for: .history) == .alreadyUsedBy(.main))

        #expect(h.registrar.held[.snippets] == HK.snippets)
        #expect(h.entry(.snippets) == nil)
        #expect(h.noComboDoubled)
        #expect(h.installs == 0)
    }
}
