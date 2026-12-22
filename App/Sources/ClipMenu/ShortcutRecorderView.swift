import SwiftUI
import DragonKit
import AppKit
import Carbon.HIToolbox

// Hot-key capture control for the Shortcuts preferences pane.
// Replaces the legacy ShortcutRecorder framework / SRRecorderControl
// (PrefsWindowController.m:556-613). Captures one key + modifiers, converts to
// Carbon keyCode + modifier mask (the values RegisterEventHotKey and the legacy
// `hotKeys` plist use), and asks the menu hot-key bindings to rebind live.
//
// A modifier is required (matches the legacy recorder, which rejects bare keys);
// Escape cancels recording. Delete or Forward Delete alone clears the shortcut,
// as does the × inside a set recorder (#174), except under the Main Menu guard.

// MARK: - Carbon ⇄ Cocoa helpers

enum KeyComboFormatter {
    /// Cocoa modifier flags → Carbon modifier mask (cmdKey/shiftKey/optionKey/controlKey).
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.shift)   { mask |= UInt32(shiftKey) }
        if flags.contains(.option)  { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }

    /// Human-readable combo, e.g. "⇧⌘V". Modifier glyph order matches macOS.
    static func displayString(for combo: HotKeyCenter.Combo) -> String {
        keyCaps(for: combo).joined()
    }

    /// The combo as separate keys in display order, e.g. ["⇧", "⌘", "V"].
    static func keyCaps(for combo: HotKeyCenter.Combo) -> [String] {
        var caps: [String] = []
        if combo.modifiers & UInt32(controlKey) != 0 { caps.append("⌃") }
        if combo.modifiers & UInt32(optionKey)  != 0 { caps.append("⌥") }
        if combo.modifiers & UInt32(shiftKey)   != 0 { caps.append("⇧") }
        if combo.modifiers & UInt32(cmdKey)     != 0 { caps.append("⌘") }
        caps.append(keyString(forKeyCode: combo.keyCode) ?? "?")
        return caps
    }

    /// Key character for a virtual key code via the current keyboard layout.
    /// Port of legacy CMUtilities.m:56-93 (`transformKeyCode`). Display-only:
    /// returns nil on failure (the combo still binds correctly).
    static func keyString(forKeyCode keyCode: UInt32) -> String? {
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        guard let layoutPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPtr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }

        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var realLength = 0
        let status = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &realLength,
                &chars
            )
        }
        guard status == noErr, realLength > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: realLength).uppercased()
    }
}

// MARK: - AppKit recorder control

@MainActor
final class ShortcutRecorderControl: NSView {
    /// The current shortcut, or nil when cleared.
    var combo: HotKeyCenter.Combo? { didSet { stateChanged() } }

    /// The × inside the right edge, shown while a shortcut is set.
    let clearButton = ShortcutClearButton()

    // The control reaches the outside world only through these, so it runs
    // headlessly in tests. `wire(to:hotKey:rowLabel:)` connects them to a
    // MenuHotKeyBindings.

    /// Applies the rebind and reports the outcome. On a rejection the control keeps
    /// the previous combo, beeps, and briefly shows why (see `keyDown`).
    var onCapture: ((HotKeyCenter.Combo) -> MainMenuController.RebindOutcome)?
    /// Clears the shortcut; `.refusedMainNeeded` under the Main Menu guard.
    var onClear: (() -> MenuHotKeyBindings.ClearOutcome)?
    /// False under the Main Menu guard: the × is drawn disabled and refuses.
    var isClearAllowed: () -> Bool = { true }
    /// Called once when capture starts and once when it ends, whichever way.
    var onBeginRecording: (() -> Void)?
    var onEndRecording: (() -> Void)?
    /// The error sound. Tests replace it to count beeps silently.
    var beep: () -> Void = { NSSound.beep() }

    /// Transient rejection message shown in place of the combo for a moment after
    /// a failed capture (e.g. "Already used by History menu"), then cleared.
    private var feedback: String? { didSet { needsDisplay = true } }
    private var feedbackTask: Task<Void, Never>?

    /// True while capturing a shortcut. Changed only by `beginRecording` and
    /// `endRecording`.
    private(set) var isRecording = false { didSet { stateChanged() } }

    init(combo: HotKeyCenter.Combo?) {
        self.combo = combo
        super.init(frame: .zero)
        wantsLayer = true
        accessibilityField.owner = self
        addSubview(accessibilityField)
        clearButton.owner = self
        addSubview(clearButton)
        refreshLocalizedText()
        stateChanged()
        linkKeyViews()
        NotificationCenter.default.addObserver(
            self, selector: #selector(languageChanged), name: .dragonLanguageChanged, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }

    /// Redraw and show the × only when a shortcut is set and not capturing.
    private func stateChanged() {
        let hidden = combo == nil || isRecording
        if clearButton.isHidden != hidden {
            clearButton.isHidden = hidden
            linkKeyViews()
        }
        clearButton.needsDisplay = true
        needsDisplay = true
    }

    @objc private func languageChanged() { refreshLocalizedText() }

    // MARK: Keyboard focus

    // Tab order: this recorder, then its × while shown, then the next row.
    // Whoever sets either view's next key view (a caller or the window's
    // automatic loop) sets the row's next; the links are then rebuilt.
    private weak var rowNextKeyView: NSView?

    override var nextKeyView: NSView? {
        get { super.nextKeyView }
        set {
            if newValue !== clearButton { rowNextKeyView = newValue }
            linkKeyViews()
        }
    }

    /// Called when someone sets the ×'s next key view.
    fileprivate func clearButtonNextKeyViewSet(_ view: NSView?) {
        if view !== self { rowNextKeyView = view }
        linkKeyViews()
    }

    private func linkKeyViews() {
        if clearButton.isHidden {
            super.nextKeyView = rowNextKeyView
        } else {
            super.nextKeyView = clearButton
            clearButton.link(next: rowNextKeyView)
        }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    // MARK: Accessibility

    // A client sees the row as a group of two sibling buttons, both real
    // subviews: the shortcut field (`accessibilityField`) and, while shown,
    // the ×. VoiceOver and AX snapshot tools don't look inside a button, so
    // the × can't be a child of a recorder that is itself a button. AppKit's
    // children attribute for a view lists its subviews and skips an
    // `accessibilityChildren()` override, so the field is a subview rather
    // than a virtual element.

    /// The row's label, e.g. "Main Menu".
    var accessibilityRowLabel = ""

    /// The shortcut field as a client sees it: a button with the row label,
    /// whose value is what the field shows and whose press starts recording.
    let accessibilityField = ShortcutFieldAccessibilityView()

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { accessibilityRowLabel }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // AppKit declares this callback nonisolated but always calls it on the
        // main thread, so reading the views' state here is safe.
        let onCross = MainActor.assumeIsolated {
            let cross = NSAccessibility.screenRect(fromView: clearButton, rect: clearButton.bounds)
            return !clearButton.isHidden && cross.contains(point)
        }
        return onCross ? clearButton : accessibilityField
    }
    /// Keyboard focus on the recorder is focus on its field.
    override var accessibilityFocusedUIElement: Any? { accessibilityField }

    /// The field's press action.
    fileprivate func pressedByAccessibility() { beginRecording() }

    private func refreshLocalizedText() {
        clearButton.toolTip = L("Clear Shortcut")
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        accessibilityField.frame = NSRect(origin: .zero, size: newSize)
        let side: CGFloat = 16
        clearButton.frame = NSRect(x: newSize.width - side - 4, y: (newSize.height - side) / 2,
                                   width: side, height: side)
    }

    // MARK: Recording session

    /// Start capturing. A registered Carbon hot-key consumes its keystroke
    /// system-wide, so `onBeginRecording` pauses the menu hot-keys.
    private func beginRecording() {
        window?.makeFirstResponder(self)
        guard !isRecording else { return }
        isRecording = true
        if let window {
            // The window stops being key or closes: end capture, so the
            // hot-keys come back while the user is elsewhere.
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(windowEndsRecording),
                               name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(windowEndsRecording),
                               name: NSWindow.willCloseNotification, object: window)
            observedWindow = window
        }
        onBeginRecording?()
    }

    /// The one exit from capture. Every way out comes through here, so
    /// `onEndRecording` runs exactly once per session.
    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        if let observedWindow {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: observedWindow)
            self.observedWindow = nil
        }
        onEndRecording?()
    }

    private weak var observedWindow: NSWindow?

    @objc private func windowEndsRecording(_ note: Notification) { endRecording() }

    override func mouseDown(with event: NSEvent) {
        beginRecording()
    }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Leaving the window mid-recording: make sure the hot-keys come back.
        if newWindow !== window { endRecording() }
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            // Space or Return on the focused recorder starts capture, as a click
            // does. Focus alone never does.
            let isActivation = [kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode))
            if isActivation && KeyComboFormatter.carbonModifiers(from: event.modifierFlags) == 0 {
                beginRecording()
            } else {
                super.keyDown(with: event)
            }
            return
        }

        if event.keyCode == UInt16(kVK_Escape) {
            endRecording()
            return
        }

        let modifiers = KeyComboFormatter.carbonModifiers(from: event.modifierFlags)
        let isDelete = event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)
        if modifiers == 0 && isDelete {
            // Clear and stop; under the Main Menu guard beep and keep recording,
            // as for any other bare key.
            if requestClear() { endRecording() }
            return
        }
        guard modifiers != 0 else {
            beep() // legacy recorder requires a modifier
            return
        }

        let newCombo = HotKeyCenter.Combo(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        // Apply the capture before ending, so the hot-keys come back with it:
        // a new Main combo that registers is the way in even when the old one
        // can't come back, and the icon then stays as it is.
        let outcome = onCapture?(newCombo) ?? .registrationFailed
        endRecording()
        switch outcome {
        case .bound:
            feedback = nil
            combo = newCombo
        case .conflict(let other):
            beep()
            showFeedback(String(format: L("Already used by %@"), other.localizedName))
        case .registrationFailed:
            beep()
            showFeedback(L("Shortcut unavailable"))
        }
    }

    /// Clear the shortcut. Refused under the Main Menu guard: beep, nothing
    /// stored. Returns whether it cleared.
    @discardableResult
    func requestClear() -> Bool {
        guard isClearAllowed(), onClear?() == .cleared else {
            beep()
            return false
        }
        feedback = nil
        combo = nil
        return true
    }

    /// Show `message` in place of the combo, then clear it after a short delay so
    /// the control returns to displaying the (unchanged) current shortcut.
    private func showFeedback(_ message: String) {
        feedback = message
        feedbackTask?.cancel()
        feedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.feedback = nil
        }
    }

    /// The combo, or the "Record Shortcut" placeholder when cleared.
    var displayText: String {
        combo.map(KeyComboFormatter.displayString(for:)) ?? L("Record Shortcut")
    }

    /// What the field shows now: the capture prompt, transient feedback, or
    /// `displayText`.
    var shownText: String {
        isRecording ? L("Type shortcut…") : (feedback ?? displayText)
    }

    // MARK: Following the bindings

    /// Test seam, nil in the app: runs after every refresh from the bindings,
    /// so a test can count refreshes and stop a hosted pane that never settles.
    static var didRefresh: ((ShortcutRecorderControl) -> Void)?

    private weak var followedBindings: MenuHotKeyBindings?
    private var followedHotKey: MainMenuController.MenuHotKey?
    /// The pane this recorder is in: it shows only feedback addressed there.
    private(set) var placement: ShortcutRecorderPlacement = .settings

    /// Track `hotKey` in `bindings`: refresh now and on every change.
    func follow(_ bindings: MenuHotKeyBindings, hotKey: MainMenuController.MenuHotKey) {
        let center = NotificationCenter.default
        if let old = followedBindings {
            center.removeObserver(self, name: MenuHotKeyBindings.didChangeNotification, object: old)
        }
        followedBindings = bindings
        followedHotKey = hotKey
        center.addObserver(self, selector: #selector(bindingsChanged),
                           name: MenuHotKeyBindings.didChangeNotification, object: bindings)
        refreshFromBindings()
    }

    /// A change was posted: refresh, and show any feedback it carries for the
    /// row in this recorder's pane. Feedback arrives only here, never during a
    /// SwiftUI update.
    @objc private func bindingsChanged(_ note: Notification) {
        refreshFromBindings()
        if let hotKey = followedHotKey,
           let posted = MenuHotKeyBindings.feedback(in: note, for: hotKey, origin: placement) {
            showFeedback(posted.localizedText)
        }
    }

    /// Show the row's stored binding and the guard state. Only reads the
    /// bindings: SwiftUI calls it from `updateNSView`, where a write to the
    /// observed bindings would invalidate the panes reading them and update
    /// them again without end.
    func refreshFromBindings() {
        guard let bindings = followedBindings, let hotKey = followedHotKey else { return }
        combo = bindings.currentCombo(for: hotKey)
        clearButton.needsDisplay = true
        Self.didRefresh?(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
        (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.stroke()

        let text = shownText
        let color: NSColor = isRecording ? .labelColor
            : (feedback != nil ? .systemRed : (combo == nil ? .secondaryLabelColor : .labelColor))
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: color,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let point = NSPoint(x: (bounds.width - size.width) / 2,
                            y: (bounds.height - size.height) / 2)
        (text as NSString).draw(at: point, withAttributes: attrs)
    }
}

// MARK: - Wiring to the bindings

extension ShortcutRecorderControl {
    /// The row's label without its trailing colon ("Main Menu:" → "Main Menu").
    static func rowLabel(for hotKey: MainMenuController.MenuHotKey) -> String {
        let key: String
        switch hotKey {
        case .main: key = "Main Menu:"
        case .history: key = "History Menu:"
        case .snippets: key = "Snippets Menu:"
        }
        return L(key).trimmingCharacters(in: CharacterSet(charactersIn: ":：").union(.whitespaces))
    }

    /// Connect this control to `hotKey` in `bindings`: capture rebinds, the ×
    /// and Delete clear, the Main Menu guard disables clearing, and capture
    /// pauses every hot-key until it ends. The control then follows the
    /// bindings live, showing any feedback posted for its row in `placement`'s
    /// pane.
    func wire(to bindings: MenuHotKeyBindings, hotKey: MainMenuController.MenuHotKey, rowLabel: String? = nil,
              placement: ShortcutRecorderPlacement = .settings) {
        accessibilityRowLabel = rowLabel ?? Self.rowLabel(for: hotKey)
        self.placement = placement
        onCapture = { combo in bindings.rebind(hotKey, to: combo) }
        onClear = { bindings.clear(hotKey) }
        isClearAllowed = { !(hotKey == .main && bindings.isMainRequired) }
        onBeginRecording = { bindings.setSuspended(true, origin: placement) }
        onEndRecording = { bindings.setSuspended(false) }
        follow(bindings, hotKey: hotKey)
    }
}

// MARK: - Clear button (×)

/// The × inside a set recorder. A real control of its own: clicking it clears
/// without starting a recording. Under the Main Menu guard it is drawn pale,
/// reported disabled, and refuses with a beep.
@MainActor
final class ShortcutClearButton: NSView {
    weak var owner: ShortcutRecorderControl?

    private var isHovered = false { didSet { needsDisplay = true } }

    // Darker on hover.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    /// True under the Main Menu guard. Read live from the owner.
    var isRefused: Bool { !(owner?.isClearAllowed() ?? true) }

    override func draw(_ dirtyRect: NSRect) {
        let color: NSColor = isRefused ? .quaternaryLabelColor
            : (isHovered ? .secondaryLabelColor : .tertiaryLabelColor)
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            .applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let size = image.size
        image.draw(in: NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                              width: size.width, height: size.height))
    }

    /// Clear through the owner, which beeps when the guard refuses.
    private func activate() {
        owner?.requestClear()
    }

    // MARK: Mouse and keyboard

    private var isPressed = false

    override var acceptsFirstResponder: Bool { !isHidden }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var nextKeyView: NSView? {
        get { super.nextKeyView }
        set {
            if let owner { owner.clearButtonNextKeyViewSet(newValue) } else { super.nextKeyView = newValue }
        }
    }

    /// Set by the owner's key-view links.
    fileprivate func link(next view: NSView?) { super.nextKeyView = view }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    // Handled here so a click on the × never reaches the recorder and starts
    // a recording. Activates on release inside, like a standard button.
    override func mouseDown(with event: NSEvent) { isPressed = true }

    override func mouseUp(with event: NSEvent) {
        defer { isPressed = false }
        guard isPressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        activate()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Space),
           KeyComboFormatter.carbonModifiers(from: event.modifierFlags) == 0 {
            activate()
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { !isHidden }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { L("Clear Shortcut") }
    override func isAccessibilityEnabled() -> Bool { !isRefused }
    override func accessibilityPerformPress() -> Bool {
        activate()
        return true
    }
}

// MARK: - Shortcut field (accessibility)

/// The recorder's shortcut field as an accessibility button, a sibling of the
/// × inside the recorder's group. It covers the recorder, draws nothing and
/// takes no mouse events (the recorder handles them); it reads everything
/// live from the recorder.
@MainActor
final class ShortcutFieldAccessibilityView: NSView {
    weak var owner: ShortcutRecorderControl?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { owner?.accessibilityRowLabel }
    /// What the field shows: the combo, "Record Shortcut", "Type shortcut…"
    /// while recording, or a moment's feedback.
    override func accessibilityValue() -> Any? { owner?.shownText }
    override func isAccessibilityEnabled() -> Bool { true }
    override func isAccessibilityFocused() -> Bool {
        guard let owner else { return false }
        return owner.window?.firstResponder === owner
    }
    override func accessibilityPerformPress() -> Bool {
        guard let owner else { return false }
        owner.pressedByAccessibility()
        return true
    }
}

// MARK: - Where a recorder appears

/// The two places a recorder appears. Each sets up its recorders the same way
/// (one wiring function), differing only in the row label and the size.
enum ShortcutRecorderPlacement: CaseIterable, CustomStringConvertible {
    /// Settings › Shortcuts: "Main Menu:" rows, 150 × 24.
    case settings
    /// Onboarding step 4: "Main menu" rows, 130 × 24.
    case onboarding

    var description: String { self == .settings ? "settings" : "onboarding" }

    var size: CGSize {
        switch self {
        case .settings: CGSize(width: 150, height: 24)
        case .onboarding: CGSize(width: 130, height: 24)
        }
    }

    /// The label the pane shows beside the row, also the recorder's
    /// accessibility label.
    @MainActor func rowLabel(for hotKey: MainMenuController.MenuHotKey) -> String {
        switch self {
        case .settings:
            return ShortcutRecorderControl.rowLabel(for: hotKey)
        case .onboarding:
            switch hotKey {
            case .main: return L("Main menu")
            case .history: return L("History menu")
            case .snippets: return L("Snippets menu")
            }
        }
    }

    /// A recorder for `hotKey` wired to `bindings`, as this pane shows it.
    @MainActor func makeControl(for hotKey: MainMenuController.MenuHotKey,
                                bindings: MenuHotKeyBindings) -> ShortcutRecorderControl {
        let control = ShortcutRecorderControl(combo: nil)
        control.setFrameSize(size)
        control.wire(to: bindings, hotKey: hotKey, rowLabel: rowLabel(for: hotKey), placement: self)
        return control
    }
}

// MARK: - SwiftUI wrapper

/// The recorder for one menu hot-key, wired to the menu hot-key bindings
/// (the app's live ones unless injected). Used by Settings › Shortcuts and
/// onboarding step 4; give it `.frame` of `placement.size`.
struct ShortcutRecorder: NSViewRepresentable {
    let hotKey: MainMenuController.MenuHotKey
    var placement: ShortcutRecorderPlacement = .settings
    /// nil: `MainMenuController.shared.hotKeyBindings`.
    var bindings: MenuHotKeyBindings? = nil

    func makeNSView(context: Context) -> ShortcutRecorderControl {
        placement.makeControl(for: hotKey, bindings: bindings ?? MainMenuController.shared.hotKeyBindings)
    }

    func updateNSView(_ nsView: ShortcutRecorderControl, context: Context) {
        nsView.accessibilityRowLabel = placement.rowLabel(for: hotKey)
        nsView.refreshFromBindings()
    }
}
