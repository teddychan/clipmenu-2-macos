import Testing
import SwiftUI
import AppKit
import Observation
import Synchronization
import DragonKit
@testable import ClipMenu

// A hosted recorder pane must settle (PR 175 release test): onboarding step 4
// went to 100% CPU on a fresh state because each recorder's `updateNSView`
// took its pending feedback, a write to the @Observable bindings that
// invalidated the very views that had just read it, so they updated forever.
// These host the real panes in an offscreen window (never ordered front) and
// turn the run loop a bounded number of times; a looping build is stopped and
// fails by assertion instead of hanging the suite.
// Nested in the `.serialized` ShortcutRecorderViewCoverageTests, as the combo
// display reads the keyboard layout (TIS).

/// One pane hosted in an offscreen window (never ordered front), counting
/// its recorders' refreshes through `ShortcutRecorderControl.didRefresh`.
@MainActor
final class HostedSettle {
    /// Refreshes the pane's three recorders may make while it settles. A
    /// settled pane makes a handful; a looping one passes this at once.
    static let bound = 60

    let window: NSWindow
    private(set) var refreshes = 0
    /// A recorder passed `bound` and was stopped (see `counted`).
    private(set) var ranAway = false
    /// Runaway recorders, cut off from every bindings (see `counted`).
    private var stopped: Set<ObjectIdentifier> = []

    init<V: View>(_ view: V, size: NSSize) {
        window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
                          styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        ShortcutRecorderControl.didRefresh = { [weak self] in self?.counted($0) }
        window.contentView = NSHostingView(rootView: view)
    }

    func close() {
        ShortcutRecorderControl.didRefresh = nil
        window.close()
    }

    /// A SwiftUI update loop never returns to the run loop, so the pump below
    /// can't stop it. Past `bound`, each recorder that refreshes again is cut
    /// off from the bindings, which ends the loop: the test then fails by
    /// assertion instead of hanging the suite.
    private func counted(_ control: ShortcutRecorderControl) {
        let id = ObjectIdentifier(control)
        guard control.window === window, !stopped.contains(id) else { return }
        refreshes += 1
        guard refreshes > Self.bound else { return }
        ranAway = true
        stopped.insert(id)
        // The control holds what it follows weakly: following bindings that
        // are released at once leaves it following nothing, so its later
        // updates read and write nothing.
        control.follow(MenuHotKeyBindings(registrar: RecorderFakeRegistrar(), defaults: Self.scratch), hotKey: .main)
    }

    private static let scratch = UserDefaults(suiteName: "HostedSettle.scratch")!

    var recorders: [ShortcutRecorderControl] { Self.recorders(in: window.contentView!) }

    private static func recorders(in view: NSView) -> [ShortcutRecorderControl] {
        ((view as? ShortcutRecorderControl).map { [$0] } ?? []) + view.subviews.flatMap(recorders)
    }

    func recorder(labelled label: String) -> ShortcutRecorderControl? {
        recorders.first { $0.accessibilityLabel() == label }
    }

    /// Lay out and turn the run loop `turns` times, 20 ms each.
    private func pump(turns: Int) {
        for _ in 0..<turns {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// Settle, then check nothing more happens: a handful of refreshes while
    /// settling, none afterwards, and no recorder had to be stopped.
    func expectSettles(sourceLocation: SourceLocation = #_sourceLocation) {
        pump(turns: 10)
        let settled = refreshes
        pump(turns: 10)
        #expect(!ranAway, "a recorder kept updating", sourceLocation: sourceLocation)
        #expect(settled <= Self.bound, sourceLocation: sourceLocation)
        #expect(refreshes - settled == 0, sourceLocation: sourceLocation)
    }
}

extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct RecorderSettleTests {
        typealias Kit = ShortcutRecorderTestKit
        typealias MenuHotKey = MainMenuController.MenuHotKey

        /// Restore Defaults posts History "Shortcut unavailable" before the
        /// pane exists: History was cleared and its default refuses to register.
        private func pendHistoryFeedback(_ harness: RecorderBindingsHarness) {
            harness.bindings.registerAll()
            harness.bindings.clear(.history)
            harness.registrar.refused = [MenuHotKey.history.defaultCombo]
            #expect(harness.bindings.restoreDefaults())
        }

        /// The real first-run wizard on step 4, on the harness's bindings and
        /// isolated defaults.
        private func onboardingStep4(_ harness: RecorderBindingsHarness) -> HostedSettle {
            harness.defaults.set(OnboardingStep.features.rawValue, forKey: PreferenceKeys.onboardingStep)
            let view = OnboardingView(permissions: OnboardingPermissions(), onFinish: {},
                                      hotKeyBindings: harness.bindings)
                .defaultAppStorage(harness.defaults)
            return HostedSettle(view, size: NSSize(width: 560, height: 620))
        }

        private func shortcutsPane(_ harness: RecorderBindingsHarness) -> HostedSettle {
            HostedSettle(ShortcutsPreferencesView(bindings: harness.bindings).defaultAppStorage(harness.defaults),
                         size: NSSize(width: 520, height: 300))
        }

        // MARK: Onboarding step 4

        @Test func onboardingStep4SettlesOnAFreshState() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let pane = onboardingStep4(harness)
                defer { pane.close() }
                pane.expectSettles()
                #expect(pane.recorders.count == 3)
            }
        }

        @Test func onboardingStep4SettlesWithFeedbackPendingAndStillShowsNewFeedback() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                pendHistoryFeedback(harness)
                let pane = onboardingStep4(harness)
                defer { pane.close() }
                pane.expectSettles()

                harness.bindings.postFeedback(.unavailable, for: .snippets, origin: .onboarding)
                #expect(pane.recorder(labelled: "Snippets menu")?.shownText == "Shortcut unavailable")
                pane.expectSettles()
            }
        }

        // MARK: Settings › Shortcuts

        @Test func shortcutsPaneSettlesOnAFreshState() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let pane = shortcutsPane(harness)
                defer { pane.close() }
                pane.expectSettles()
                #expect(pane.recorders.count == 3)
            }
        }

        @Test func shortcutsPaneSettlesWithFeedbackPendingAndStillShowsNewFeedback() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                pendHistoryFeedback(harness)
                let pane = shortcutsPane(harness)
                defer { pane.close() }
                pane.expectSettles()

                harness.bindings.postFeedback(.alreadyUsedBy(.main), for: .snippets)
                #expect(pane.recorder(labelled: "Snippets Menu")?.shownText == "Already used by Main menu")
                pane.expectSettles()
            }
        }

        // MARK: What an accessibility client finds in the hosted pane

        /// Walk the hosted pane's accessibility tree from its window: one
        /// enabled shortcut button per row (label, value) and one separate
        /// "Clear Shortcut" button inside each row, Main's disabled under the
        /// guard (no icon).
        private func expectShortcutAndClearButtons(_ pane: HostedSettle, labels: [MenuHotKey: String],
                                                   sourceLocation: SourceLocation = #_sourceLocation) {
            let buttons = Kit.accessibilityButtons(under: pane.window)
            for hotKey in MenuHotKey.allCases {
                let shortcut = buttons.filter { $0.label == labels[hotKey] }
                #expect(shortcut.count == 1, "\(hotKey)", sourceLocation: sourceLocation)
                #expect(shortcut.first?.value == KeyComboFormatter.displayString(for: hotKey.defaultCombo),
                        sourceLocation: sourceLocation)
                #expect(shortcut.first?.isEnabled == true, sourceLocation: sourceLocation)

                guard let row = pane.recorder(labelled: labels[hotKey]!), let window = row.window else {
                    Issue.record("no recorder for \(hotKey)", sourceLocation: sourceLocation)
                    continue
                }
                let rowOnScreen = window.convertToScreen(row.convert(row.bounds, to: nil))
                let clear = buttons.filter { $0.label == "Clear Shortcut" && rowOnScreen.contains($0.frame) }
                #expect(clear.count == 1, "\(hotKey)", sourceLocation: sourceLocation)
                #expect(clear.first?.isEnabled == (hotKey != .main), "\(hotKey)", sourceLocation: sourceLocation)
                #expect(clear.first?.leadsBack(to: pane.window) == true, sourceLocation: sourceLocation)
            }
            #expect(buttons.filter { $0.label == "Clear Shortcut" }.count == 3, sourceLocation: sourceLocation)
        }

        @Test func shortcutsPaneExposesEachClearButtonToAccessibility() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: false)
                let pane = shortcutsPane(harness)
                defer { pane.close() }
                pane.expectSettles()
                expectShortcutAndClearButtons(pane, labels: [.main: "Main Menu", .history: "History Menu",
                                                             .snippets: "Snippets Menu"])
            }
        }

        @Test func onboardingStep4ExposesEachClearButtonToAccessibility() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: false)
                let pane = onboardingStep4(harness)
                defer { pane.close() }
                pane.expectSettles()
                expectShortcutAndClearButtons(pane, labels: [.main: "Main menu", .history: "History menu",
                                                             .snippets: "Snippets menu"])
            }
        }

        // MARK: The refresh SwiftUI calls only reads

        @Test func refreshNeitherTakesFeedbackNorMutatesObservedState() {
            Kit.inLanguage(.en) {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let history = harness.control(for: .history)
                pendHistoryFeedback(harness)
                // A first refresh tracks what the row reads, as SwiftUI does
                // in updateNSView; a second must not change any of it.
                let invalidated = Atomic(false)
                withObservationTracking { history.refreshFromBindings() } onChange: {
                    invalidated.store(true, ordering: .relaxed)
                }
                history.refreshFromBindings()
                let wasInvalidated = invalidated.load(ordering: .relaxed)
                #expect(!wasInvalidated)
            }
        }
    }
}
