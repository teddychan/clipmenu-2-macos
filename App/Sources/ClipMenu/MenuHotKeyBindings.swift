import Foundation
import Observation
import Carbon.HIToolbox
import DragonKit

// The three menu hot-key bindings (#174): what is stored in `hotKeys`, what is
// live in Carbon, clearing, rebinding and the Main Menu guard. Carbon and the
// menu-bar icon come in through injected seams, so tests run without either.
//
// Storage keeps the legacy `hotKeys` shape {identifier: {keyCode, modifiers}}
// (PTKeyCombo plistRepresentation). A cleared row is the sentinel
// {"cleared": 1}. A missing or unreadable entry means the row's default.

/// Registers one menu hot-key with the system. `register` succeeding replaces
/// that row's previous registration (released only after the new one is in);
/// failing leaves the previous registration live.
@MainActor
protocol MenuHotKeyRegistrar: AnyObject {
    func register(_ combo: HotKeyCenter.Combo, for hotKey: MainMenuController.MenuHotKey) -> Bool
    func unregister(_ hotKey: MainMenuController.MenuHotKey)
}

/// Production registrar: Carbon via HotKeyCenter, firing `action` on press.
@MainActor
final class CarbonMenuHotKeyRegistrar: MenuHotKeyRegistrar {
    private let center: HotKeyCenter
    private let action: (MainMenuController.MenuHotKey) -> Void
    private var ids: [MainMenuController.MenuHotKey: UInt32] = [:]

    init(center: HotKeyCenter = .shared, action: @escaping (MainMenuController.MenuHotKey) -> Void) {
        self.center = center
        self.action = action
    }

    func register(_ combo: HotKeyCenter.Combo, for hotKey: MainMenuController.MenuHotKey) -> Bool {
        let action = self.action
        guard let id = center.register(combo, action: { action(hotKey) }) else { return false }
        if let old = ids[hotKey] { center.unregister(old) }
        ids[hotKey] = id
        return true
    }

    func unregister(_ hotKey: MainMenuController.MenuHotKey) {
        if let old = ids.removeValue(forKey: hotKey) { center.unregister(old) }
    }
}

/// The way into ClipMenu besides the Main Menu hot-key: the menu-bar icon.
/// `isIconVisible` reports the real status item, never the preference: only an
/// item that is in the menu bar and visible counts (AppKit can keep one hidden).
/// `revealIcon` puts it there and reports whether it is visible afterwards.
struct WayInGateway {
    var isIconVisible: @MainActor () -> Bool
    var revealIcon: @MainActor () -> Bool

    /// Before launch wiring: no icon, nothing to reveal. Keeps Main required.
    static let unavailable = WayInGateway(isIconVisible: { false }, revealIcon: { false })
}

/// Whether the Main Menu hot-key must stay live: the icon is not in the menu
/// bar, or the user chose None (it would be gone at the next launch).
enum MainMenuGuard {
    static func isMainRequired(iconInstalled: Bool, iconPreferenceShown: Bool) -> Bool {
        !iconInstalled || !iconPreferenceShown
    }
}

@MainActor @Observable
final class MenuHotKeyBindings {
    typealias MenuHotKey = MainMenuController.MenuHotKey
    typealias Combo = HotKeyCenter.Combo

    /// Posted (object: the bindings) after any stored or live binding changes or
    /// feedback is posted, for AppKit views such as the recorder. Feedback
    /// travels in the notification itself (`feedback(in:for:origin:)`).
    static let didChangeNotification = Notification.Name("MenuHotKeyBindingsDidChange")

    /// A validated `hotKeys` entry. `unset` covers both missing and unreadable.
    enum StoredEntry: Equatable {
        case unset
        case combo(Combo)
        case cleared
    }

    enum ClearOutcome: Equatable {
        case cleared
        case refusedMainNeeded
    }

    /// Transient text for a row's recorder, posted by a bulk change such as
    /// Restore Defaults and shown once by that row in the pane that made the
    /// change.
    enum Feedback: Equatable {
        case alreadyUsedBy(MenuHotKey)
        case unavailable

        @MainActor var localizedText: String {
            switch self {
            case .alreadyUsedBy(let other): return String(format: L("Already used by %@"), other.localizedName)
            case .unavailable: return L("Shortcut unavailable")
            }
        }
    }

    @ObservationIgnored private let registrar: MenuHotKeyRegistrar
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> TimeInterval
    @ObservationIgnored var wayIn: WayInGateway

    /// Bumped on every change, so SwiftUI views reading bindings re-render.
    private(set) var revision = 0
    // Not observed: every change to these is followed by `changed()`, so views
    // re-render through `revision`, and a recorder reading them during a
    // SwiftUI update must never count as reading observed state.
    /// What is registered right now, per row. Absent = not live.
    @ObservationIgnored private var liveCombos: [MenuHotKey: Combo] = [:]
    /// Between beginRecording and endRecording: every row is released on purpose.
    @ObservationIgnored private var isRecording = false
    /// The pane whose recorder started the recording, told of rows that fail
    /// to come back when it ends.
    @ObservationIgnored private var recordingOrigin: ShortcutRecorderPlacement = .settings
    /// Inside loadAndRepair, before the rows are registered.
    @ObservationIgnored private var isLoading = false
    /// Inside repairWayIn, so a reveal that hides the icon again can't recurse.
    @ObservationIgnored private var isRepairing = false

    /// How many times in a rapid burst a hide may be answered by revealing the
    /// icon again, so an icon that keeps hiding a moment after each reveal
    /// can't loop forever.
    static let automaticRevealLimit = 3
    /// Seconds after the last automatic reveal within which a hide counts as
    /// part of the same burst: only a hide strictly inside it is rapid. One
    /// arriving exactly this long after, or later, starts the count again.
    /// Measured on `now`, which counts time asleep (`secondsIncludingSleep`).
    nonisolated static let rapidRetryWindow: TimeInterval = 10
    /// Reveals made in answer to a hide since the last reset (launch or
    /// restore, the end of a recording, choosing Show, Main getting a combo,
    /// or a hide `rapidRetryWindow` or more after the last such reveal).
    @ObservationIgnored private var automaticReveals = 0
    /// When the last reveal answering a hide was made, on `now`.
    @ObservationIgnored private var lastAutomaticReveal: TimeInterval?

    /// The order a way-in repair tries its two remedies in (spec #174).
    enum RepairOrder {
        /// Launch, restore and a hide: Main's default first, then the icon.
        case mainDefaultFirst
        /// The end of a recording and choosing Show: the icon first, then
        /// Main's default.
        case iconFirst
    }

    /// Seconds since boot on a monotonic clock that keeps running while the Mac
    /// sleeps (`CLOCK_MONOTONIC_RAW`). Time asleep counts as time the icon
    /// stayed visible: a hide just after wake follows hours of the icon being
    /// there, so it is not rapid. Awake-time uptime (`systemUptime`) would stop
    /// during sleep and treat that hide as part of a burst from before it,
    /// leaving the icon hidden if the burst had reached the limit.
    nonisolated static func secondsIncludingSleep() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }

    /// `now`: a monotonic clock in seconds (`secondsIncludingSleep`), injected
    /// so tests can space hides apart without sleeping.
    init(registrar: MenuHotKeyRegistrar, defaults: UserDefaults = .standard, wayIn: WayInGateway = .unavailable,
         now: @escaping () -> TimeInterval = MenuHotKeyBindings.secondsIncludingSleep) {
        self.registrar = registrar
        self.defaults = defaults
        self.wayIn = wayIn
        self.now = now
    }

    // MARK: Validation (pure)

    nonisolated static let allowedModifiers = cmdKey | shiftKey | optionKey | controlKey

    /// Validate one raw `hotKeys` entry. Integers are range-checked before any
    /// conversion to UInt32, so a bad file, hand edit or restored sidecar can
    /// never trap.
    nonisolated static func validatedEntry(_ raw: Any?) -> StoredEntry {
        guard let entry = raw as? [String: Int] else { return .unset }
        if let cleared = entry["cleared"] {
            return cleared == 1 && entry.count == 1 ? .cleared : .unset
        }
        guard let code = entry["keyCode"], let mods = entry["modifiers"],
              (0...127).contains(code),
              mods != 0, mods & ~allowedModifiers == 0 else { return .unset }
        return .combo(Combo(keyCode: UInt32(code), modifiers: UInt32(mods)))
    }

    /// The binding a whole `hotKeys` dictionary gives `hotKey`: its combo, nil
    /// when cleared, or the default when missing or unreadable.
    nonisolated static func binding(for hotKey: MenuHotKey, in hotKeys: [String: Any]?) -> Combo? {
        switch validatedEntry(hotKeys?[hotKey.rawValue]) {
        case .unset: return hotKey.defaultCombo
        case .combo(let combo): return combo
        case .cleared: return nil
        }
    }

    /// The other row already bound to `combo`, or nil. A cleared row (nil) never
    /// conflicts with anything.
    static func conflictingHotKey(for combo: Combo?,
                                  excluding hotKey: MenuHotKey,
                                  current: (MenuHotKey) -> Combo?) -> MenuHotKey? {
        guard let combo else { return nil }
        return MenuHotKey.allCases.first { $0 != hotKey && current($0) == combo }
    }

    // MARK: Reading

    /// The stored binding: a combo, or nil when cleared.
    func currentCombo(for hotKey: MenuHotKey) -> Combo? {
        _ = revision
        return Self.binding(for: hotKey, in: defaults.dictionary(forKey: PreferenceKeys.hotKeys))
    }

    func isCleared(_ hotKey: MenuHotKey) -> Bool { currentCombo(for: hotKey) == nil }

    /// True when the row's last registration succeeded and it is still held.
    func isLive(_ hotKey: MenuHotKey) -> Bool { liveCombos[hotKey] != nil }

    /// The combo registered for the row right now, if any.
    func liveCombo(for hotKey: MenuHotKey) -> Combo? { liveCombos[hotKey] }

    /// showStatusItem: 0 = None, default 1 (Show).
    var iconPreferenceShown: Bool {
        _ = revision
        return (defaults.object(forKey: PreferenceKeys.showStatusItem) as? Int ?? 1) != 0
    }

    var isMainRequired: Bool {
        MainMenuGuard.isMainRequired(iconInstalled: wayIn.isIconVisible(), iconPreferenceShown: iconPreferenceShown)
    }

    // MARK: Registration

    /// Register every row from storage. A cleared row releases any live hot-key.
    /// Rows whose combo changes are released first, so swapped combos can't
    /// collide with their own old registrations.
    func registerAll() {
        let wanted = Dictionary(uniqueKeysWithValues: MenuHotKey.allCases.map { ($0, currentCombo(for: $0)) })
        for hotKey in MenuHotKey.allCases {
            let target = wanted[hotKey] ?? nil
            if let live = liveCombos[hotKey], live != target { release(hotKey) }
        }
        for hotKey in MenuHotKey.allCases {
            if let combo = wanted[hotKey] ?? nil { _ = register(combo, for: hotKey) }
        }
        changed()
    }

    /// The launch and backup-restore path: apply the icon preference, load and
    /// register the rows, then repair the way in if neither is there.
    func loadAndRepair() {
        // The rows are not registered yet, so a visibility change meanwhile must
        // not repair; the way-in check at the end reads the icon again.
        isLoading = true
        if iconPreferenceShown && !wayIn.isIconVisible() { _ = wayIn.revealIcon() }
        // Drop duplicates in order Main, History, Snippets: a later row that
        // repeats an earlier combo is stored cleared.
        var taken: Set<Combo> = []
        for hotKey in MenuHotKey.allCases {
            guard let combo = currentCombo(for: hotKey) else { continue }
            if !taken.insert(combo).inserted { store(.cleared, for: hotKey) }
        }
        registerAll()
        isLoading = false
        automaticReveals = 0
        repairWayIn(.mainDefaultFirst)
    }

    /// The icon was hidden or shown (the user dragged it out of the menu bar, or
    /// a reveal took). Refresh the UI, and if it left neither the icon nor Main
    /// as a way in, repair at once. A recording in progress repairs when it
    /// ends, so capture stays unobstructed.
    func iconVisibilityChanged() {
        if !isRecording && !isLoading { repairWayIn(.mainDefaultFirst, answeringAHide: true) }
        changed()
    }

    /// The one way-in repair. If neither the icon is visible nor Main is live,
    /// try both remedies once each, in `order`, re-reading the way in after
    /// each: give Main its default ⇧⌘V (when no other row holds it), and
    /// reveal the icon. If both fail nothing more can be done now; the state
    /// stays truthful (Main required, clearing Main and None refused).
    ///
    /// `answeringAHide`: the repair answers the icon being hidden. Such reveals
    /// count toward `automaticRevealLimit`; at the limit only Main is tried
    /// until `rapidRetryWindow` has passed since the last such reveal.
    private func repairWayIn(_ order: RepairOrder, answeringAHide: Bool = false) {
        guard !isRepairing, !hasWayIn else { return }
        isRepairing = true
        defer { isRepairing = false }
        let remedies: [() -> Void] = order == .mainDefaultFirst
            ? [giveMainItsDefault, { self.revealIcon(answeringAHide: answeringAHide) }]
            : [{ self.revealIcon(answeringAHide: answeringAHide) }, giveMainItsDefault]
        for remedy in remedies where !hasWayIn { remedy() }
        changed()
    }

    /// The way-in invariant on live state: the icon is visible or Main is live.
    private var hasWayIn: Bool { wayIn.isIconVisible() || isLive(.main) }

    /// Remedy: Main on its default ⇧⌘V, stored, if no other row holds it and
    /// it registers.
    private func giveMainItsDefault() {
        let mainDefault = MenuHotKey.main.defaultCombo
        let heldByAnotherRow = MenuHotKey.allCases.contains { $0 != .main && currentCombo(for: $0) == mainDefault }
        guard !heldByAnotherRow, register(mainDefault, for: .main) else { return }
        store(.unset, for: .main)
        automaticReveals = 0
    }

    /// Remedy: put the icon in the menu bar now. Show (the only automatic
    /// change to General) is stored only once the icon is really visible.
    private func revealIcon(answeringAHide: Bool) {
        if answeringAHide {
            // Only rapid retries are capped. The window is measured from the
            // last automatic reveal, which only a reveal moves: a hide
            // `rapidRetryWindow` or more after it (the icon stayed visible a
            // while) starts the count again, while hides arriving faster
            // never reset it, so a fast hide-reveal loop still stops.
            if let last = lastAutomaticReveal, now() - last >= Self.rapidRetryWindow { automaticReveals = 0 }
            guard automaticReveals < Self.automaticRevealLimit else { return }
            automaticReveals += 1
            lastAutomaticReveal = now()
        }
        _ = wayIn.revealIcon()
        if wayIn.isIconVisible() { defaults.set(1, forKey: PreferenceKeys.showStatusItem) }
    }

    /// Pause every row while a recorder captures (a live Carbon hot-key swallows
    /// its own keystroke); resuming re-registers from storage.
    /// `origin`: the pane whose recorder captures.
    func setSuspended(_ suspended: Bool, origin: ShortcutRecorderPlacement = .settings) {
        if suspended { beginRecording(origin: origin) } else { endRecording() }
    }

    /// Release every row while a recorder of `origin`'s pane captures.
    func beginRecording(origin: ShortcutRecorderPlacement = .settings) {
        isRecording = true
        recordingOrigin = origin
        for hotKey in MenuHotKey.allCases { release(hotKey) }
        changed()
    }

    /// The single exit from recording: re-register every row, then check the way
    /// in. Main failing while the icon is absent reveals the icon at once (and
    /// stores Show once it is visible), else gives Main its default; any row
    /// that fails keeps its stored combo and is told "Shortcut unavailable" in
    /// the pane that recorded.
    func endRecording() {
        isRecording = false
        registerAll()
        let failed = MenuHotKey.allCases.filter { currentCombo(for: $0) != nil && !isLive($0) }
        if !failed.isEmpty {
            changed(feedback: Dictionary(uniqueKeysWithValues: failed.map { ($0, Feedback.unavailable) }),
                    origin: recordingOrigin)
        }
        automaticReveals = 0
        repairWayIn(.iconFirst)
    }

    // MARK: Changing

    /// Bind `hotKey` to `combo` live and store it. The new combo is registered
    /// before the old one is released, so Main is never left without one. On
    /// failure nothing changes: the row keeps its previous state, cleared or not.
    @discardableResult
    func rebind(_ hotKey: MenuHotKey, to combo: Combo) -> MainMenuController.RebindOutcome {
        if let other = Self.conflictingHotKey(for: combo, excluding: hotKey, current: { currentCombo(for: $0) }) {
            return .conflict(other)
        }
        guard register(combo, for: hotKey) else { return .registrationFailed }
        store(.combo(combo), for: hotKey)
        if hotKey == .main { automaticReveals = 0 }
        changed()
        return .bound
    }

    /// Clear `hotKey`: store the sentinel and release it. Refused for Main while
    /// Main is the only sure way in.
    @discardableResult
    func clear(_ hotKey: MenuHotKey) -> ClearOutcome {
        if hotKey == .main && isMainRequired { return .refusedMainNeeded }
        store(.cleared, for: hotKey)
        release(hotKey)
        changed()
        return .cleared
    }

    // MARK: Status Bar icon (General pane)

    /// Whether None may be chosen: only while Main has a live hot-key (not
    /// cleared, and its registration succeeded).
    var canHideIcon: Bool {
        _ = revision
        return isLive(.main)
    }

    /// Set the "Status Bar icon style" preference. Show is stored and the icon
    /// goes into the menu bar at once. None only takes effect at the next launch
    /// (the icon stays this session); it is refused, returning false and storing
    /// nothing, while Main has no live hot-key.
    @discardableResult
    func setIconPreferenceShown(_ shown: Bool) -> Bool {
        if shown {
            defaults.set(1, forKey: PreferenceKeys.showStatusItem)
            automaticReveals = 0
            // The reveal may not take: the Main Menu guard reads the icon itself.
            // With no way in, the repair reveals and falls back to Main's default.
            if hasWayIn {
                if !wayIn.isIconVisible() { _ = wayIn.revealIcon() }
            } else {
                repairWayIn(.iconFirst)
            }
        } else {
            guard canHideIcon else { return false }
            defaults.set(0, forKey: PreferenceKeys.showStatusItem)
        }
        changed()
        return true
    }

    // MARK: Restore Defaults

    /// All three rows store their default combo (missing or equal entries).
    var isAtDefaults: Bool {
        MenuHotKey.allCases.allSatisfy { currentCombo(for: $0) == $0.defaultCombo }
    }

    /// Put all three rows back on ⇧⌘V, ⌃⌘V and ⇧⌘B. Returns false, changing
    /// nothing, when they already are.
    ///
    /// Order (spec #174): release History and Snippets first, so swapped rows
    /// can't collide with their own old bindings, while Main stays live. Main's
    /// default replaces its old binding only if it registers; otherwise Main
    /// keeps its old combo. Then History and Snippets: a row whose default Main
    /// still holds is stored cleared; any other failure clears the row too.
    /// Rows that didn't get their default are told why in `origin`'s pane (the
    /// button is in Settings).
    @discardableResult
    func restoreDefaults(origin: ShortcutRecorderPlacement = .settings) -> Bool {
        guard !isAtDefaults else { return false }
        var feedback: [MenuHotKey: Feedback] = [:]
        release(.history)
        release(.snippets)

        if register(MenuHotKey.main.defaultCombo, for: .main) {
            store(.unset, for: .main)
            automaticReveals = 0
        } else {
            feedback[.main] = .unavailable
        }
        let mainCombo = currentCombo(for: .main)
        for hotKey in [MenuHotKey.history, .snippets] {
            if mainCombo == hotKey.defaultCombo {
                store(.cleared, for: hotKey)
                feedback[hotKey] = .alreadyUsedBy(.main)
            } else if register(hotKey.defaultCombo, for: hotKey) {
                store(.unset, for: hotKey)
            } else {
                store(.cleared, for: hotKey)
                feedback[hotKey] = .unavailable
            }
        }
        changed(feedback: feedback, origin: origin)
        return true
    }

    // MARK: Feedback

    // Feedback is carried by the change notification that announces it and
    // kept nowhere else: only recorders of the pane it is addressed to, alive
    // when it is posted, can show it. Feedback nobody showed then is gone, so
    // it can never appear later (a pane reopened, another change posted).

    private static let feedbackKey = "feedback"
    private static let originKey = "origin"

    /// Tell `hotKey`'s recorder in `origin`'s pane `feedback`, once.
    func postFeedback(_ feedback: Feedback, for hotKey: MenuHotKey, origin: ShortcutRecorderPlacement = .settings) {
        changed(feedback: [hotKey: feedback], origin: origin)
    }

    /// The feedback `note` carries for `hotKey`'s recorder in `origin`'s pane.
    static func feedback(in note: Notification, for hotKey: MenuHotKey,
                         origin: ShortcutRecorderPlacement) -> Feedback? {
        guard note.userInfo?[originKey] as? ShortcutRecorderPlacement == origin else { return nil }
        return (note.userInfo?[feedbackKey] as? [MenuHotKey: Feedback])?[hotKey]
    }

    // MARK: Internals (shared with Restore Defaults and launch repair)

    /// Register `combo` for the row, keeping the live map in step. Already live
    /// on that combo counts as success without a second registration.
    func register(_ combo: Combo, for hotKey: MenuHotKey) -> Bool {
        if liveCombos[hotKey] == combo { return true }
        guard registrar.register(combo, for: hotKey) else { return false }
        liveCombos[hotKey] = combo
        return true
    }

    func release(_ hotKey: MenuHotKey) {
        registrar.unregister(hotKey)
        liveCombos[hotKey] = nil
    }

    /// Persist a row in the legacy schema. `.unset` removes the entry (default).
    func store(_ entry: StoredEntry, for hotKey: MenuHotKey) {
        var all = defaults.dictionary(forKey: PreferenceKeys.hotKeys) ?? [:]
        switch entry {
        case .unset: all[hotKey.rawValue] = nil
        case .cleared: all[hotKey.rawValue] = ["cleared": 1]
        case .combo(let combo): all[hotKey.rawValue] = ["keyCode": Int(combo.keyCode), "modifiers": Int(combo.modifiers)]
        }
        defaults.set(all, forKey: PreferenceKeys.hotKeys)
    }

    /// Bump the revision and tell AppKit observers, with any `feedback` for
    /// `origin`'s pane.
    func changed(feedback: [MenuHotKey: Feedback] = [:], origin: ShortcutRecorderPlacement = .settings) {
        revision &+= 1
        let info: [String: Any]? = feedback.isEmpty ? nil : [Self.feedbackKey: feedback, Self.originKey: origin]
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self, userInfo: info)
    }
}
