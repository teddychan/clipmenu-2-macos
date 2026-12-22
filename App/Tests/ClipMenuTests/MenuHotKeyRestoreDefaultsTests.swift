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

/// The feedback the bindings deliver with their change notifications, as a
/// recorder of each pane would receive it. Create it before the change.
@MainActor
final class FeedbackLog: NSObject {
    typealias MenuHotKey = MainMenuController.MenuHotKey
    private(set) var delivered: [(origin: ShortcutRecorderPlacement, hotKey: MenuHotKey,
                                  feedback: MenuHotKeyBindings.Feedback)] = []

    init(_ bindings: MenuHotKeyBindings) {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
                                               name: MenuHotKeyBindings.didChangeNotification, object: bindings)
    }

    @objc private func changed(_ note: Notification) {
        for origin in ShortcutRecorderPlacement.allCases {
            for hotKey in MenuHotKey.allCases {
                if let feedback = MenuHotKeyBindings.feedback(in: note, for: hotKey, origin: origin) {
                    delivered.append((origin, hotKey, feedback))
                }
            }
        }
    }

    /// The feedback delivered for `hotKey` to `origin`'s pane, nil if none;
    /// fails if more than one was.
    func feedback(for hotKey: MenuHotKey, origin: ShortcutRecorderPlacement = .settings,
                  sourceLocation: SourceLocation = #_sourceLocation) -> MenuHotKeyBindings.Feedback? {
        let matching = delivered.filter { $0.origin == origin && $0.hotKey == hotKey }
        #expect(matching.count <= 1, sourceLocation: sourceLocation)
        return matching.first?.feedback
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

        let log = FeedbackLog(h.bindings)
        #expect(h.bindings.restoreDefaults())
        #expect(Array(h.registrar.log[before...]) == [
            "unregister HistoryMenu", "unregister SnippetsMenu",
            "register ClipMenu", "register HistoryMenu", "register SnippetsMenu",
        ])
        #expect(h.registrar.held == [.main: HK.main, .history: HK.history, .snippets: HK.snippets])
        #expect(h.bindings.isAtDefaults)
        #expect(log.feedback(for: .main) == nil)
        #expect(log.feedback(for: .history) == nil)
        #expect(log.feedback(for: .snippets) == nil)
        #expect(h.noComboDoubled)
    }

    @Test func mainKeepsItsLiveComboWhenItsDefaultFails() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.store(["ClipMenu": HK.plist(HK.altK)])
        h.bindings.registerAll()
        h.registrar.refused = [HK.main]

        let log = FeedbackLog(h.bindings)
        #expect(h.bindings.restoreDefaults())
        #expect(h.registrar.held[.main] == HK.altK)
        #expect(h.bindings.liveCombo(for: .main) == HK.altK)
        #expect(h.entry(.main) == HK.plist(HK.altK))
        #expect(!h.bindings.isCleared(.main))
        #expect(log.feedback(for: .main) == .unavailable)
        #expect(h.registrar.held[.history] == HK.history)
        #expect(h.registrar.held[.snippets] == HK.snippets)
        #expect(h.installs == 0)
    }

    @Test func historyIsClearedWhenItsDefaultFails() {
        let h = WayInHarness()
        h.store(["HistoryMenu": HK.plist(HK.altK)])
        h.bindings.registerAll()
        h.registrar.refused = [HK.history]

        let log = FeedbackLog(h.bindings)
        #expect(h.bindings.restoreDefaults())
        #expect(h.entry(.history) == ["cleared": 1])
        #expect(h.bindings.isCleared(.history))
        #expect(!h.bindings.isLive(.history))
        #expect(h.registrar.held[.history] == nil)
        #expect(log.feedback(for: .history) == .unavailable)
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

        let log = FeedbackLog(h.bindings)
        #expect(h.bindings.restoreDefaults())
        #expect(h.registrar.held[.main] == HK.history)
        #expect(h.bindings.isLive(.main))
        #expect(h.entry(.main) == HK.plist(HK.history))
        #expect(log.feedback(for: .main) == .unavailable)

        #expect(h.entry(.history) == ["cleared": 1])
        #expect(!h.bindings.isLive(.history))
        #expect(log.feedback(for: .history) == .alreadyUsedBy(.main))

        #expect(h.registrar.held[.snippets] == HK.snippets)
        #expect(h.entry(.snippets) == nil)
        #expect(h.noComboDoubled)
        #expect(h.installs == 0)
    }
}
