import Testing
import AppKit
@testable import ClipMenu

// The way-in invariant (#174) with a menu-bar item that is retained but hidden:
// AppKit can restore the item hidden, the user can drag it out, or macOS can
// refuse to show it. Only a visible item is a way in. The bindings are wired to
// a real StatusItemController on fake items through the same `connect` call
// App.swift makes, so no real status item is created.

/// Bindings on isolated defaults and a fake registrar, wired to a
/// StatusItemController on a fake status bar.
@MainActor
final class StatusItemWayInHarness {
    let suite = "StatusItemWayInTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let registrar = FakeHotKeyRegistrar()
    let bar = FakeStatusBar()
    let controller: StatusItemController
    let bindings: MenuHotKeyBindings

    init() {
        defaults = UserDefaults(suiteName: suite)!
        controller = bar.controller()
        bindings = MenuHotKeyBindings(registrar: registrar, defaults: defaults)
        controller.connect(to: bindings, menu: { NSMenu() })
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    func store(_ entries: [String: Any]) { defaults.set(entries, forKey: PreferenceKeys.hotKeys) }

    func entry(_ hotKey: MainMenuController.MenuHotKey) -> [String: Int]? {
        defaults.dictionary(forKey: PreferenceKeys.hotKeys)?[hotKey.rawValue] as? [String: Int]
    }

    var showStatusItem: Int? { defaults.object(forKey: PreferenceKeys.showStatusItem) as? Int }
    var item: FakeStatusItem? { bar.item }

    /// Launched with Show and every row live, then the user drags the icon out.
    static func launchedThenHidden() -> StatusItemWayInHarness {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        h.item?.userHides()
        return h
    }
}

@Suite @MainActor
struct HiddenStatusItemWayInTests {

    // MARK: The guard reads visibility, not retention

    @Test func aHiddenItemKeepsMainRequiredAndChangesNothingElse() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        #expect(!h.bindings.isMainRequired)
        let revision = h.bindings.revision

        h.item?.userHides()
        #expect(h.bindings.revision > revision)   // the UI refreshes
        #expect(h.bindings.isMainRequired)
        #expect(h.item?.isVisible == false)       // left hidden: Main is live
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.showStatusItem == 1)
        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
        #expect(h.entry(.main) == nil)
        #expect(h.bindings.isLive(.main))
    }

    // MARK: Launch and restore (loadAndRepair)

    @Test func launchWithShowRevealsAnItemRestoredHidden() {
        let h = StatusItemWayInHarness()
        h.bar.restoredHidden = true
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])

        h.bindings.loadAndRepair()
        #expect(h.item?.isVisible == true)
        #expect(h.controller.isVisible)
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(!h.bindings.isLive(.main))
    }

    @Test func launchWithShowWhenTheItemWontShowGivesMainItsDefault() {
        let h = StatusItemWayInHarness()
        h.bar.staysHidden = true
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])

        h.bindings.loadAndRepair()
        #expect(!h.controller.isVisible)
        #expect(h.entry(.main) == nil)
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.bindings.isMainRequired)
        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
    }

    @Test func launchWithNoneAndMainUnavailableRevealsAnItemRestoredHidden() {
        let h = StatusItemWayInHarness()
        h.bar.restoredHidden = true
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])
        h.registrar.refused = [HK.main]

        h.bindings.loadAndRepair()
        #expect(h.item?.isVisible == true)
        #expect(h.showStatusItem == 1)
        #expect(!h.bindings.isLive(.main))
    }

    @Test func withNoWayPossibleNothingClaimsOne() {
        let h = StatusItemWayInHarness()
        h.bar.staysHidden = true
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])
        h.registrar.refused = [HK.main]

        h.bindings.loadAndRepair()
        #expect(!h.controller.isVisible)
        #expect(!h.bindings.isLive(.main))
        #expect(h.bindings.isMainRequired)
        #expect(!h.bindings.canHideIcon)
        #expect(!h.bindings.setIconPreferenceShown(false))
        #expect(h.showStatusItem == 1)
    }

    // MARK: Hidden mid-session

    @Test func hidingTheItemWhileMainIsClearedGivesMainItsDefaultAtOnce() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        #expect(h.bindings.clear(.main) == .cleared)

        h.item?.userHides()
        #expect(h.entry(.main) == nil)
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.bindings.isLive(.main))
        #expect(h.item?.isVisible == false)
        #expect(h.showStatusItem == 1)
    }

    @Test func hidingTheItemWhileMainCannotRegisterRevealsItAgain() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        #expect(h.bindings.clear(.main) == .cleared)
        h.registrar.refused = [HK.main]

        h.item?.userHides()
        #expect(h.item?.isVisible == true)
        #expect(h.showStatusItem == 1)
        #expect(h.entry(.main) == ["cleared": 1])
    }

    @Test func hidingTheItemWhileHistoryHoldsMainsDefaultRevealsItAgain() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1], "HistoryMenu": HK.plist(HK.main)])
        h.bindings.loadAndRepair()

        h.item?.userHides()
        #expect(h.item?.isVisible == true)
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(h.registrar.held[.history] == HK.main)
    }

    @Test func anItemThatHidesAgainOnRevealDoesNotLoop() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        #expect(h.bindings.clear(.main) == .cleared)
        h.registrar.refused = [HK.main]
        h.item?.hidesAgainOnReveal = true

        h.item?.userHides()
        #expect(!h.controller.isVisible)
        #expect(h.bindings.isMainRequired)
        #expect((h.item?.reveals ?? 0) < 5)
    }

    @Test func hidingTheItemWhileRecordingWaitsForTheEndOfRecording() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        #expect(h.bindings.clear(.main) == .cleared)

        h.bindings.beginRecording()
        h.item?.userHides()
        #expect(h.registrar.held.isEmpty)   // capture stays unobstructed
        #expect(h.item?.isVisible == false)

        h.bindings.endRecording()
        #expect(h.item?.isVisible == true)
        #expect(h.showStatusItem == 1)
        #expect(h.entry(.main) == ["cleared": 1])
    }

    // MARK: General pane

    @Test func choosingShowRevealsAHiddenItem() {
        let h = StatusItemWayInHarness.launchedThenHidden()
        #expect(h.bindings.setIconPreferenceShown(false))
        #expect(h.item?.isVisible == false)

        #expect(h.bindings.setIconPreferenceShown(true))
        #expect(h.item?.isVisible == true)
        #expect(h.showStatusItem == 1)
        #expect(h.bindings.clear(.main) == .cleared)
    }

    @Test func choosingShowWhenTheItemWontShowKeepsMainRequired() {
        let h = StatusItemWayInHarness()
        h.bar.staysHidden = true
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()

        h.bindings.setIconPreferenceShown(true)
        #expect(!h.controller.isVisible)
        #expect(h.showStatusItem == 1)
        #expect(h.bindings.isMainRequired)
        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
        #expect(h.bindings.isLive(.main))
    }

    @Test func noneIsRefusedWhileMainIsNotLiveWhateverTheItem() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.registrar.refused = [HK.main]
        h.bindings.loadAndRepair()
        h.item?.userHides()

        #expect(!h.bindings.canHideIcon)
        #expect(!h.bindings.setIconPreferenceShown(false))
        #expect(h.showStatusItem == 1)
        #expect(h.item?.isVisible == true)   // revealed again: Main can't be the way in
    }
}
