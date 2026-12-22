import Testing
import Foundation
@testable import ClipMenu

// The way-in invariant (#174): either the menu-bar icon is installed or Main
// Menu has a live hot-key. Launch and backup restore repair it (Testing
// Decisions 6a), the General picker guards it (5) and the end of recording
// re-checks it (6c, at the model level). The icon starts absent, as at launch.

@Suite @MainActor
struct MenuHotKeyRepairTests {

    // MARK: 6a. Launch and restore repair

    @Test func showWithMainClearedInstallsTheIconAndKeepsMainCleared() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])

        h.bindings.loadAndRepair()
        #expect(h.installs == 1)
        #expect(h.iconInstalled)
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(!h.bindings.isLive(.main))
        #expect(h.bindings.isLive(.history))
        #expect(h.bindings.isLive(.snippets))
    }

    @Test func noneWithMainClearedGivesMainItsDefault() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])

        h.bindings.loadAndRepair()
        #expect(h.installs == 0)
        #expect(h.bindings.currentCombo(for: .main) == HK.main)
        #expect(h.bindings.liveCombo(for: .main) == HK.main)
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.showStatusItem == 0)
    }

    @Test func noneWithMainClearedAndHistoryOnMainsDefaultInstallsTheIcon() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1], "HistoryMenu": HK.plist(HK.main)])

        h.bindings.loadAndRepair()
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(!h.bindings.isLive(.main))
        #expect(h.registrar.held[.history] == HK.main)
        #expect(h.installs == 1)
        #expect(h.showStatusItem == 1)
        #expect(h.noComboDoubled)
    }

    @Test func noneWithMainClearedAndItsDefaultRefusedInstallsTheIcon() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.store(["ClipMenu": ["cleared": 1]])
        h.registrar.refused = [HK.main]

        h.bindings.loadAndRepair()
        #expect(!h.bindings.isLive(.main))
        #expect(h.entry(.main) == ["cleared": 1])
        #expect(h.installs == 1)
        #expect(h.showStatusItem == 1)
    }

    @Test func duplicateStoredCombosClearTheLaterRow() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        // History repeats Main's combo, Snippets repeats History's default.
        h.store(["ClipMenu": HK.plist(HK.altK), "HistoryMenu": HK.plist(HK.altK),
                 "SnippetsMenu": HK.plist(HK.history)])

        h.bindings.loadAndRepair()
        #expect(h.entry(.main) == HK.plist(HK.altK))
        #expect(h.registrar.held[.main] == HK.altK)
        #expect(h.entry(.history) == ["cleared": 1])
        #expect(!h.bindings.isLive(.history))
        #expect(h.entry(.snippets) == HK.plist(HK.history))
        #expect(h.registrar.held[.snippets] == HK.history)
        #expect(h.noComboDoubled)
        #expect(h.installs == 0)
    }

    // MARK: 5. Show installs the icon; None is guarded

    @Test func choosingShowInstallsTheIconBeforeMainMayBeCleared() {
        let h = WayInHarness()
        h.iconInstalled = false   // launched with None, so no icon this session
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.registerAll()
        #expect(h.bindings.clear(.main) == .refusedMainNeeded)
        #expect(h.entry(.main) == nil)

        #expect(h.bindings.setIconPreferenceShown(true))
        #expect(h.installs == 1)
        #expect(h.showStatusItem == 1)
        #expect(h.bindings.clear(.main) == .cleared)
        #expect(h.entry(.main) == ["cleared": 1])
    }

    @Test func choosingNoneIsRefusedWhileMainIsCleared() {
        let h = WayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.registerAll()
        #expect(h.bindings.clear(.main) == .cleared)

        #expect(!h.bindings.canHideIcon)
        #expect(!h.bindings.setIconPreferenceShown(false))
        #expect(h.showStatusItem == 1)
    }

    @Test func choosingNoneIsRefusedWhileMainsRegistrationFailed() {
        let h = WayInHarness()
        h.registrar.refused = [HK.main]
        h.bindings.registerAll()
        #expect(!h.bindings.isCleared(.main))

        #expect(!h.bindings.canHideIcon)
        #expect(!h.bindings.setIconPreferenceShown(false))
        #expect(h.showStatusItem == nil)
    }

    @Test func choosingNoneIsAcceptedWhileMainIsLive() {
        let h = WayInHarness()
        h.bindings.registerAll()

        #expect(h.bindings.canHideIcon)
        #expect(h.bindings.setIconPreferenceShown(false))
        #expect(h.showStatusItem == 0)
        #expect(h.iconInstalled)   // None applies at the next launch
        #expect(h.installs == 0)
    }

    // MARK: 6c. End of recording (model level; each recorder exit calls this)

    @Test func endingRecordingReRegistersMainAndLeavesTheIconAlone() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.bindings.registerAll()

        h.bindings.beginRecording()
        #expect(h.registrar.held.isEmpty)
        h.bindings.endRecording()
        #expect(h.bindings.isLive(.main))
        #expect(h.registrar.held[.main] == HK.main)
        #expect(h.installs == 0)
        #expect(h.showStatusItem == 0)
    }

    @Test func mainFailingToReRegisterWithTheIconAbsentInstallsTheIconAtOnce() {
        let h = WayInHarness()
        h.iconInstalled = false
        h.defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        h.bindings.registerAll()

        h.bindings.beginRecording()
        h.registrar.refused = [HK.main]
        h.bindings.endRecording()
        #expect(!h.bindings.isLive(.main))
        #expect(h.entry(.main) == nil)   // keeps its stored combo
        #expect(h.installs == 1)
        #expect(h.iconInstalled)
        #expect(h.showStatusItem == 1)
    }

    @Test func mainFailingToReRegisterWithTheIconInstalledChangesNoPreference() {
        let h = WayInHarness()
        h.defaults.set(1, forKey: PreferenceKeys.showStatusItem)
        h.bindings.registerAll()

        h.bindings.setSuspended(true)
        h.registrar.refused = [HK.main]
        h.bindings.setSuspended(false)
        #expect(!h.bindings.isLive(.main))
        #expect(h.installs == 0)
        #expect(h.showStatusItem == 1)
    }

    @Test func anotherRowFailingToReRegisterKeepsItsComboWithFeedback() {
        let h = WayInHarness()
        h.store(["SnippetsMenu": HK.plist(HK.altK)])
        h.bindings.registerAll()

        h.bindings.setSuspended(true)
        h.registrar.refused = [HK.altK]
        let log = FeedbackLog(h.bindings)
        h.bindings.setSuspended(false)
        #expect(!h.bindings.isLive(.snippets))
        #expect(h.entry(.snippets) == HK.plist(HK.altK))
        #expect(log.feedback(for: .snippets) == .unavailable)
        #expect(log.feedback(for: .history) == nil)
        #expect(h.bindings.isLive(.main))
    }
}
