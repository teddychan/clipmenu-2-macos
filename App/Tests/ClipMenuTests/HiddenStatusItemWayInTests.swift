import Testing
import AppKit
@testable import ClipMenu

// The way-in invariant (#174) with a menu-bar item that is retained but hidden:
// AppKit can restore the item hidden, the user can drag it out, or macOS can
// refuse to show it. Only a visible item is a way in. The bindings are wired to
// a real StatusItemController on fake items through the same `connect` call
// App.swift makes, so no real status item is created.

/// A clock the tests advance by hand, in seconds.
@MainActor
final class FakeClock {
    var now: TimeInterval = 1_000
    func advance(by seconds: TimeInterval) { now += seconds }
}

/// Bindings on isolated defaults and a fake registrar, wired to a
/// StatusItemController on a fake status bar.
@MainActor
final class StatusItemWayInHarness {
    let suite = "StatusItemWayInTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let registrar = FakeHotKeyRegistrar()
    let bar = FakeStatusBar()
    let clock = FakeClock()
    let controller: StatusItemController
    let bindings: MenuHotKeyBindings

    init() {
        defaults = UserDefaults(suiteName: suite)!
        controller = bar.controller()
        let clock = clock
        bindings = MenuHotKeyBindings(registrar: registrar, defaults: defaults, now: { clock.now })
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
        #expect(h.showStatusItem == 0)   // a refused reveal doesn't claim Show
        #expect(h.item?.reveals == 1)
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

    @Test func hidingTheItemWhenItWontComeBackAndHistoryHoldsMainsDefaultLeavesStateTruthful() {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1], "HistoryMenu": HK.plist(HK.main)])
        h.bindings.loadAndRepair()
        h.item?.staysHidden = true

        h.item?.userHides()
        #expect(h.item?.reveals == 1)
        #expect(!h.controller.isVisible)
        #expect(!h.bindings.isLive(.main))
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(h.registrar.held[.history] == HK.main)
        #expect(h.bindings.isMainRequired)
        #expect(!h.bindings.setIconPreferenceShown(false))
    }

    // MARK: Hides delivered on a later event turn (review round 2)

    /// Launched with Show, Main cleared and unable to register: every hide is
    /// answered by revealing the icon again.
    static func revealingOnEveryHide() -> StatusItemWayInHarness {
        let h = StatusItemWayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.loadAndRepair()
        #expect(h.bindings.clear(.main) == .cleared)
        h.registrar.refused = [HK.main]
        return h
    }

    /// The hide comes after each reveal has returned (a later KVO turn), so
    /// the synchronous re-entrancy guard can't see it.
    func hideAfterEveryReveal(_ h: StatusItemWayInHarness, times: Int) {
        for _ in 0..<times where h.item?.isVisible == true { h.item?.userHides() }
    }

    @Test func deferredHidesStopBeingAnsweredAtTheRetryLimit() {
        let h = Self.revealingOnEveryHide()
        let before = h.item?.reveals ?? 0

        hideAfterEveryReveal(h, times: 50)
        #expect((h.item?.reveals ?? 0) - before == MenuHotKeyBindings.automaticRevealLimit)
        #expect(!h.controller.isVisible)
        #expect(!h.bindings.isLive(.main))
        #expect(h.bindings.isMainRequired)
        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
        #expect(!h.bindings.setIconPreferenceShown(false))
    }

    @Test func choosingShowAfterTheRetryLimitRevealsAgainAndResetsIt() {
        let h = Self.revealingOnEveryHide()
        hideAfterEveryReveal(h, times: 50)
        #expect(!h.controller.isVisible)

        #expect(h.bindings.setIconPreferenceShown(true))
        #expect(h.controller.isVisible)
        let before = h.item?.reveals ?? 0
        hideAfterEveryReveal(h, times: 50)
        #expect((h.item?.reveals ?? 0) - before == MenuHotKeyBindings.automaticRevealLimit)
    }

    @Test func mainsDefaultIsStillTriedOnAHideAtTheRetryLimit() {
        let h = Self.revealingOnEveryHide()
        hideAfterEveryReveal(h, times: 50)
        #expect(h.bindings.setIconPreferenceShown(true))
        hideAfterEveryReveal(h, times: MenuHotKeyBindings.automaticRevealLimit)
        #expect(h.controller.isVisible)

        h.registrar.refused = []
        h.item?.userHides()
        #expect(!h.controller.isVisible)
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.entry(.main) == nil)
    }

    // MARK: Hides spaced apart (review round 3)

    /// The reviewer's case: Main cleared, ⇧⌘V held by another app, the icon
    /// hidden again and again, hours apart. Each hide comes after the icon has
    /// stayed visible a while, so each is answered.
    @Test func hidesHoursApartAreAlwaysAnswered() {
        let h = Self.revealingOnEveryHide()
        for hide in 1...6 {
            h.clock.advance(by: 3 * 60 * 60)
            h.item?.userHides()
            #expect(h.item?.isVisible == true, "hide \(hide)")
            #expect(h.controller.isVisible, "hide \(hide)")
        }
        #expect(h.showStatusItem == 1)
        #expect(h.entry(.main) == ["cleared": 1])
    }

    /// Hides each a little under the window after the last reveal never reset
    /// the count, so a loop slower than an instant still stops at the limit.
    @Test func hidesInsideTheWindowStillStopAtTheRetryLimit() {
        let h = Self.revealingOnEveryHide()
        let before = h.item?.reveals ?? 0

        for _ in 0..<50 where h.item?.isVisible == true {
            h.clock.advance(by: MenuHotKeyBindings.rapidRetryWindow - 1)
            h.item?.userHides()
        }
        #expect((h.item?.reveals ?? 0) - before == MenuHotKeyBindings.automaticRevealLimit)
        #expect(!h.controller.isVisible)
    }

    /// After a burst hits the limit, a hide once the window has passed since
    /// the last reveal is answered again, with no user action.
    @Test func aHideAfterTheWindowRecoversFromTheRetryLimit() {
        let h = Self.revealingOnEveryHide()
        hideAfterEveryReveal(h, times: 50)
        #expect(!h.controller.isVisible)

        // The icon comes back by some other route (macOS, the user) and then
        // hides once the window has passed.
        h.clock.advance(by: MenuHotKeyBindings.rapidRetryWindow + 1)
        h.item?.isVisible = true
        h.item?.userHides()
        #expect(h.controller.isVisible)

        // A new rapid burst is capped again.
        let before = h.item?.reveals ?? 0
        hideAfterEveryReveal(h, times: 50)
        #expect((h.item?.reveals ?? 0) - before == MenuHotKeyBindings.automaticRevealLimit - 1)
        #expect(!h.controller.isVisible)
    }

    /// The window's edge: only a hide strictly inside `rapidRetryWindow` of
    /// the last automatic reveal is rapid. One exactly at the window, or later,
    /// starts the count again and is answered.
    @Test(arguments: [
        (MenuHotKeyBindings.rapidRetryWindow - 0.001, false),
        (MenuHotKeyBindings.rapidRetryWindow, true),
        (MenuHotKeyBindings.rapidRetryWindow + 0.001, true),
    ])
    func aHideAtTheWindowsEdgeAfterTheRetryLimit(after seconds: TimeInterval, answered: Bool) {
        let h = Self.revealingOnEveryHide()
        hideAfterEveryReveal(h, times: 50)
        #expect(!h.controller.isVisible)

        h.clock.advance(by: seconds)
        h.item?.isVisible = true
        h.item?.userHides()
        #expect(h.controller.isVisible == answered)
    }

    // MARK: Sleep (review round 4)

    // The production clock counts time asleep (`secondsIncludingSleep`), so a
    // night's sleep is modelled here as the clock simply moving on.

    /// A burst that reached the limit with the icon left visible, then the Mac
    /// sleeps for hours; a hide just after wake is not rapid and is answered.
    @Test func aHideAfterSleepFollowingABurstAtTheLimitIsAnswered() {
        let h = Self.revealingOnEveryHide()
        for _ in 0..<MenuHotKeyBindings.automaticRevealLimit { h.item?.userHides() }
        #expect(h.controller.isVisible)   // the last reveal took

        h.clock.advance(by: 8 * 60 * 60)  // asleep overnight
        h.item?.userHides()
        #expect(h.controller.isVisible)
    }

    /// A burst that ended at the limit with the icon hidden stays hidden across
    /// sleep: no hide arrives, so nothing reveals it (the designed stop). Once
    /// the icon comes back after wake, its next hide is answered.
    @Test func aBurstStoppedAtTheLimitStaysStoppedAcrossSleepUntilTheIconReturns() {
        let h = Self.revealingOnEveryHide()
        hideAfterEveryReveal(h, times: 50)
        let reveals = h.item?.reveals ?? 0

        h.clock.advance(by: 8 * 60 * 60)
        #expect(!h.controller.isVisible)
        #expect(h.item?.reveals == reveals)

        h.item?.isVisible = true
        h.item?.userHides()
        #expect(h.controller.isVisible)
    }

    /// The default clock is the one that counts time asleep: a reading sits
    /// between two readings of the system's continuous clock (seconds since
    /// boot, sleep included) taken before and after it. An awake-time uptime
    /// clock falls behind the first reading by the time the Mac has slept
    /// since boot, so it fails here on any Mac that has slept.
    @Test func theDefaultClockCountsTimeAsleep() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func continuousSeconds() -> TimeInterval {
            TimeInterval(mach_continuous_time()) * TimeInterval(timebase.numer)
                / TimeInterval(timebase.denom) / 1_000_000_000
        }
        // The readings convert ticks to seconds separately, so allow a
        // microsecond of rounding.
        let rounding = 0.000_001
        let before = continuousSeconds()
        let reading = MenuHotKeyBindings.secondsIncludingSleep()
        let after = continuousSeconds()
        #expect(reading >= before - rounding)
        #expect(reading <= after + rounding)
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

    /// The reveal for Show doesn't take: Main's unclaimed default is tried.
    @Test func choosingShowWhenTheItemWontShowGivesAClearedMainItsDefault() {
        let h = StatusItemWayInHarness()
        h.bar.staysHidden = true
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1], "HistoryMenu": HK.plist(HK.main)])
        h.bindings.loadAndRepair()
        #expect(!h.bindings.isLive(.main))
        #expect(h.bindings.rebind(.history, to: HK.altK) == .bound)

        #expect(h.bindings.setIconPreferenceShown(true))
        #expect(!h.controller.isVisible)
        #expect(h.showStatusItem == 1)
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.entry(.main) == nil)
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
