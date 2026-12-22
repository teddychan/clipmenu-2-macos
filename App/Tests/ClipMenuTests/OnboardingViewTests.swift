import Testing
import SwiftUI
import Carbon.HIToolbox
import ViewInspector
import DragonKit
@testable import ClipMenu

// SwiftUI-body coverage for the first-run setup wizard (`OnboardingView` and its
// private per-step subviews). The step subviews are `private struct`s, so they
// can't be constructed directly — instead we drive the whole wizard by writing
// the persisted `onboardingStep` index and inspecting the rendered tree, which
// exercises each step's body plus the shared footer / header / page-dot pieces.
//
// Plain `inspect()` is used (no `ViewHosting`): pages are selected by the
// `@AppStorage(onboardingStep)` index we set here, and every child step's own
// `@State`/`@AppStorage` renders from its default/stored value. Plain inspection
// also skips SwiftUI lifecycle, so `onAppear`/`onChange` side effects never fire.
//
// Two things are deliberately NOT asserted because they depend on the host
// machine's real Accessibility grant (`AXIsProcessTrusted()`, read at
// `OnboardingPermissions` init and not overridable): the permissions step's
// grant-state row (Granted / Not granted + grant buttons) and the permissions
// step's footer primary title (Skip vs Continue). The pure `primaryAction`
// decision behind that title is already covered in `OnboardingGateTests`.
//
// The suite is `.serialized` and `@MainActor`: `L(...)` is main-actor isolated,
// and every test writes `UserDefaults.standard` (restored via `defer`).
@MainActor
@Suite(.serialized) struct OnboardingViewTests {

    // MARK: Helpers

    /// Keys this suite writes; snapshot + restore so tests don't leak state.
    private static let touchedKeys = [
        PreferenceKeys.onboardingStep,
        PreferenceKeys.maxHistorySize,
    ]

    private func snapshot() -> [String: Any?] {
        var out: [String: Any?] = [:]
        for k in Self.touchedKeys { out[k] = UserDefaults.standard.object(forKey: k) }
        return out
    }

    private func restore(_ saved: [String: Any?]) {
        for (k, v) in saved {
            if let v { UserDefaults.standard.set(v, forKey: k) }
            else { UserDefaults.standard.removeObject(forKey: k) }
        }
    }

    /// Build the wizard positioned on `step` (its persisted resume index).
    private func wizard(on step: OnboardingStep) -> OnboardingView {
        UserDefaults.standard.set(step.rawValue, forKey: PreferenceKeys.onboardingStep)
        return OnboardingView(permissions: OnboardingPermissions(), onFinish: {})
    }

    /// True if the rendered tree contains an `Image(systemName:)` with `name`.
    private func hasSymbol(_ view: OnboardingView, _ name: String) throws -> Bool {
        try view.inspect().findAll(ViewType.Image.self).contains {
            (try? $0.actualImage()) == Image(systemName: name)
        }
    }

    // MARK: Welcome (step 1)

    @Test func welcomeShowsIntroLanguagePickerAndFeatureRows() throws {
        let saved = snapshot(); defer { restore(saved) }
        let sut = wizard(on: .welcome)

        // Hero title reads the bundle name rather than a literal, so it cannot drift from
        // whatever the build named the app. Outside a configured bundle that is the fallback.
        #expect(try sut.inspect().find(text: AppInfo.displayName).string() == AppInfo.displayName)
        _ = try sut.inspect().find(text: L("Your clipboard history and snippets, one keystroke away."))
        _ = try sut.inspect().find(text: L("Language"))

        // The three intro feature rows.
        _ = try sut.inspect().find(text: L("History at your fingertips"))
        _ = try sut.inspect().find(text: L("Snippets for what you reuse"))
        _ = try sut.inspect().find(text: L("Open it with a shortcut"))

        // Hero glyph + one of the feature glyphs.
        #expect(try hasSymbol(sut, "list.clipboard"))
        #expect(try hasSymbol(sut, "bookmark"))

        // Footer primary is a plain advance on the first step.
        _ = try sut.inspect().find(button: L("Continue"))
    }

    @Test func welcomeBackButtonIsDisabled() throws {
        let saved = snapshot(); defer { restore(saved) }
        let sut = wizard(on: .welcome)
        let back = try sut.inspect().find(button: L("Back"))
        #expect(try back.isDisabled())
    }

    // MARK: Permissions (step 2) — direct build (default test env has no sandbox)

    @Test func permissionsShowsAccessibilityHeaderAndHint() throws {
        let saved = snapshot(); defer { restore(saved) }
        let sut = wizard(on: .permissions)

        // Header + hint are shown regardless of the machine's grant state.
        _ = try sut.inspect().find(text: L("Accessibility (optional)"))
        _ = try sut.inspect().find(text: L("Lets ClipMenu 2 paste the item you pick straight into the app you're using."))
        _ = try sut.inspect().find(text: L("Accessibility"))
        _ = try sut.inspect().find(text: L("You can skip this and turn it on later in Settings."))
        #expect(try hasSymbol(sut, "accessibility"))
    }

    // MARK: History (step 3)

    @Test func historyShowsTunableRowsAndKeepCount() throws {
        let saved = snapshot(); defer { restore(saved) }
        UserDefaults.standard.set(42, forKey: PreferenceKeys.maxHistorySize)
        let sut = wizard(on: .history)

        _ = try sut.inspect().find(text: L("History essentials"))
        _ = try sut.inspect().find(text: L("Tune what ClipMenu 2 remembers. Change any of it later in Settings."))
        _ = try sut.inspect().find(text: L("Items to keep"))
        _ = try sut.inspect().find(text: L("Keep history after quitting"))
        _ = try sut.inspect().find(text: L("Store copied images"))
        // The @AppStorage-bound keep-count renders as a monospaced number.
        #expect(try sut.inspect().find(text: "42").string() == "42")
        #expect(try hasSymbol(sut, "clock.arrow.circlepath"))
    }

    // MARK: Features (step 4) — direct build shows the auto-paste row

    @Test func featuresShowsOptionsAndShortcutRows() throws {
        let saved = snapshot(); defer { restore(saved) }
        let sut = wizard(on: .features)

        _ = try sut.inspect().find(text: L("Make it yours"))
        _ = try sut.inspect().find(text: L("Turn on what you want now. Everything is in Settings later."))
        _ = try sut.inspect().find(text: L("Launch at login"))
        // Auto-paste row only exists on the direct build (the default test env).
        _ = try sut.inspect().find(text: L("Paste automatically after picking"))
        _ = try sut.inspect().find(text: L("Global shortcuts"))
        _ = try sut.inspect().find(text: L("History menu"))
        _ = try sut.inspect().find(text: L("Main menu"))
        _ = try sut.inspect().find(text: L("Snippets menu"))
        #expect(try hasSymbol(sut, "slider.horizontal.3"))
    }

    /// Step 4 uses the same recorder as Settings › Shortcuts (#174 spec 9),
    /// set up for onboarding: its row labels and the 130 × 24 size. No footer
    /// or Restore Defaults button there.
    @Test func featuresUsesTheSharedRecorderAtItsOwnSize() throws {
        let saved = snapshot(); defer { restore(saved) }
        let sut = wizard(on: .features)

        let recorders = try sut.inspect().findAll(ShortcutRecorder.self)
        let configured = try recorders.map { try $0.actualView() }
        #expect(configured.map(\.hotKey) == [.history, .main, .snippets])
        #expect(configured.allSatisfy { $0.placement == .onboarding })
        for recorder in recorders {
            let frame = try recorder.fixedFrame()
            #expect(frame.width == 130 && frame.height == 24)
        }
        // The visible row label is the recorder's accessibility label.
        for hotKey in MainMenuController.MenuHotKey.allCases {
            _ = try sut.inspect().find(text: ShortcutRecorderPlacement.onboarding.rowLabel(for: hotKey))
        }
        #expect((try? sut.inspect().find(button: L("Restore Defaults"))) == nil)
        #expect((try? sut.inspect().find(
            text: L("Click a shortcut to change it. Press Delete while recording to clear it."))) == nil)
    }

    // MARK: Footer shared across steps
    // (Step 5, which reads the keyboard layout, is tested in OnboardingDoneStepTests below.)

    @Test func footerPrimaryTitleForDeterministicSteps() throws {
        let saved = snapshot(); defer { restore(saved) }
        // Welcome / history / features all advance → "Continue".
        for step in [OnboardingStep.welcome, .history, .features] {
            let sut = wizard(on: step)
            #expect((try? sut.inspect().find(button: L("Continue"))) != nil)
        }
    }

    @Test func footerBackButtonEnabledPastWelcome() throws {
        let saved = snapshot(); defer { restore(saved) }
        let sut = wizard(on: .history)
        let back = try sut.inspect().find(button: L("Back"))
        #expect(try back.isDisabled() == false)
    }

    // MARK: Step model (OnboardingFlow) — ordering the page dots reflect

    @Test func stepEnumerationOrderAndCount() {
        // Five steps in fixed order; `rawValue` is the persisted resume index and
        // the active page-dot index the footer highlights.
        #expect(OnboardingStep.allCases.count == 5)
        #expect(OnboardingStep.allCases == [.welcome, .permissions, .history, .features, .done])
        #expect(OnboardingStep.welcome.rawValue == 0)
        #expect(OnboardingStep.done.rawValue == 4)
    }
}

// Step 5 ("You're all set") shows the History menu shortcut as it is now, read
// from the injected bindings (PR 175 retest: it showed ⌃⌘V after History was
// cleared in step 4). Its keycaps read the keyboard layout (TIS), so these are
// nested in the `.serialized` ShortcutRecorderViewCoverageTests. Each test sets
// and reads the step index synchronously on the main actor.
extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct OnboardingDoneStepTests {
        typealias Kit = ShortcutRecorderTestKit

        /// The wizard on step 5, following `harness`'s bindings.
        private func doneStep(_ harness: RecorderBindingsHarness) -> OnboardingView {
            UserDefaults.standard.set(OnboardingStep.done.rawValue, forKey: PreferenceKeys.onboardingStep)
            return OnboardingView(permissions: OnboardingPermissions(), onFinish: {},
                                  hotKeyBindings: harness.bindings)
        }

        private func texts(_ view: OnboardingView) throws -> [String] {
            try view.inspect().findAll(ViewType.Text.self).map { try $0.string() }
        }

        /// True when `caps` appear in `texts` one after another, in order.
        private func showsKeyCaps(_ caps: [String], in texts: [String]) -> Bool {
            guard texts.count >= caps.count else { return false }
            return (0...(texts.count - caps.count)).contains { Array(texts[$0..<($0 + caps.count)]) == caps }
        }

        private func withSavedStep(_ body: () throws -> Void) rethrows {
            let saved = UserDefaults.standard.object(forKey: PreferenceKeys.onboardingStep)
            defer { UserDefaults.standard.set(saved, forKey: PreferenceKeys.onboardingStep) }
            try body()
        }

        @Test func showsCompletionTheHistoryShortcutAndFinishButton() throws {
            try withSavedStep {
                try Kit.inLanguage(.en) {
                    let harness = RecorderBindingsHarness(iconInstalled: true)
                    let sut = doneStep(harness)
                    _ = try sut.inspect().find(text: "You're all set")
                    _ = try sut.inspect().find(text: "ClipMenu 2 is live in your menu bar.")
                    _ = try sut.inspect().find(text: "Open your clipboard history anytime.")
                    // The History menu default ⌃⌘V, one keycap per glyph in macOS order.
                    #expect(showsKeyCaps(["⌃", "⌘", "V"], in: try texts(sut)))
                    #expect(!(try texts(sut)).contains("Record Shortcut"))
                    _ = try sut.inspect().find(button: "Open ClipMenu 2")
                    let back = try sut.inspect().find(button: "Back")
                    #expect(try back.isDisabled() == false)
                }
            }
        }

        @Test func showsTheHistoryShortcutAsRebound() throws {
            try withSavedStep {
                let harness = RecorderBindingsHarness(iconInstalled: true)
                let optionCommandH = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(cmdKey | optionKey))
                #expect(harness.bindings.rebind(.history, to: optionCommandH) == .bound)
                let shown = try texts(doneStep(harness))
                #expect(showsKeyCaps(["⌥", "⌘", "H"], in: shown))
                #expect(!shown.contains("⌃"))
            }
        }

        @Test(arguments: [DragonLanguage.en, .zhHant])
        func saysRecordShortcutWhenHistoryIsCleared(_ language: DragonLanguage) throws {
            try withSavedStep {
                try Kit.inLanguage(language) {
                    let harness = RecorderBindingsHarness(iconInstalled: true)
                    #expect(harness.bindings.clear(.history) == .cleared)
                    let shown = try texts(doneStep(harness))
                    #expect(!shown.contains("⌃") && !shown.contains("⌘") && !shown.contains("V"))
                    #expect(shown.contains(language == .en ? "Record Shortcut" : "錄製快速鍵"))
                    // The rest of the card stays.
                    #expect(shown.contains(language == .en ? "Open your clipboard history anytime." : "隨時打開你的剪貼板記錄。"))
                }
            }
        }

        /// Step 5 stays open in an offscreen window (never ordered front)
        /// while History is changed, cleared and set back: what the hosted
        /// view draws changes each time with no reopening, and setting the
        /// default back draws the first picture again.
        @Test func aHostedStepFollowsTheHistoryShortcutWhileItStaysOpen() throws {
            try withSavedStep {
                try Kit.inLanguage(.en) {
                    let harness = RecorderBindingsHarness(iconInstalled: true)
                    let size = NSSize(width: 560, height: 652)
                    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
                                          styleMask: [.titled], backing: .buffered, defer: true)
                    window.isReleasedWhenClosed = false
                    defer { window.close() }
                    let host = NSHostingView(rootView: doneStep(harness))
                    window.contentView = host

                    /// What the hosted view draws now, after the run loop turns.
                    @MainActor func drawn() throws -> Data {
                        for _ in 0..<5 {
                            host.layoutSubtreeIfNeeded()
                            window.displayIfNeeded()
                            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                        }
                        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        return try #require(bitmap.tiffRepresentation)
                    }

                    let withDefault = try drawn()
                    let again = try drawn()
                    #expect(again == withDefault, "a settled step draws the same picture twice")

                    let optionCommandH = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_H),
                                                            modifiers: UInt32(cmdKey | optionKey))
                    #expect(harness.bindings.rebind(.history, to: optionCommandH) == .bound)
                    let rebound = try drawn()
                    #expect(rebound != withDefault)
                    let reboundTexts = try texts(doneStep(harness))
                    #expect(showsKeyCaps(["⌥", "⌘", "H"], in: reboundTexts))

                    #expect(harness.bindings.clear(.history) == .cleared)
                    let cleared = try drawn()
                    #expect(cleared != rebound)
                    #expect(cleared != withDefault)
                    let clearedTexts = try texts(doneStep(harness))
                    #expect(clearedTexts.contains("Record Shortcut"))

                    let historyDefault = MainMenuController.MenuHotKey.history.defaultCombo
                    #expect(harness.bindings.rebind(.history, to: historyDefault) == .bound)
                    let backToDefault = try drawn()
                    #expect(backToDefault == withDefault)
                }
            }
        }
    }
}
