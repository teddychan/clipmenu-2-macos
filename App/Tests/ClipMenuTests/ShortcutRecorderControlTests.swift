import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
import DragonKit
@testable import ClipMenu

// The shortcut recorder control (#174, spec Testing Decisions 6c, 7 and 7a at
// control level). The control talks to the outside only through injected
// closures, so these tests drive it headlessly with synthesized events, the
// accessibility API and an offscreen window that is never ordered front.
// Beeps go through the injectable `beep` closure, so nothing makes a sound.
//
// Nested in ShortcutRecorderViewCoverageTests so they run inside its
// `.serialized` parent: the combo display reads the keyboard layout (TIS).

/// Helpers for driving a ShortcutRecorderControl in tests. Reusable from pane
/// level tests (ticket 04).
@MainActor
enum ShortcutRecorderTestKit {
    static func key(_ keyCode: Int, _ flags: NSEvent.ModifierFlags = [], _ chars: String = "") -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: UInt16(keyCode))!
    }

    static func mouseDown() -> NSEvent {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// A mouse event at the centre of `view`, in its window's coordinates.
    static func mouse(_ type: NSEvent.EventType, on view: NSView) -> NSEvent {
        let centre = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        return NSEvent.mouseEvent(
            with: type, location: centre, modifierFlags: [],
            timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
    }

    /// Press and release the mouse on `view`.
    static func click(_ view: NSView) {
        view.mouseDown(with: mouse(.leftMouseDown, on: view))
        view.mouseUp(with: mouse(.leftMouseUp, on: view))
    }

    /// Run `body` with L() resolving `language` from the app's string tables,
    /// then put the language and strings bundle back.
    static func inLanguage<T>(_ language: DragonLanguage, _ body: () throws -> T) rethrows -> T {
        let manager = LocalizationManager.shared
        let previousBundle = manager.appStringsBundle
        manager.appStringsBundle = AppResources.bundle
        defer { manager.appStringsBundle = previousBundle }
        return try manager.withLanguage(language, body)
    }

    /// Every element an accessibility client finds walking down from `root`
    /// (a window or view): each element's children (`AXNode.children`), with
    /// ignored ones replaced by their own unignored children. Like VoiceOver
    /// and the AX snapshot tools, it does not look inside a button: a button
    /// is a leaf.
    static func accessibilityElements(under root: Any) -> [AXNode] {
        var found: [AXNode] = []
        func walk(_ element: Any) {
            for child in NSAccessibility.unignoredChildren(from: AXNode.children(of: element)) {
                let node = AXNode(child)
                found.append(node)
                if node.role != .button { walk(child) }
            }
        }
        walk(root)
        return found
    }

    /// The buttons a client finds under `root`.
    static func accessibilityButtons(under root: Any) -> [AXNode] {
        accessibilityElements(under: root).filter { $0.role == .button }
    }

    /// An offscreen window holding `views` side by side in a plain container.
    /// It is never ordered front, so nothing appears on screen.
    static func window(hosting views: [NSView]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: 40 * CGFloat(views.count)),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        for (index, view) in views.enumerated() {
            view.frame = NSRect(x: 10, y: 8 + 40 * CGFloat(index), width: 150, height: 24)
            container.addSubview(view)
        }
        window.contentView = container
        return window
    }
}

/// One accessibility element as a client reads it, whatever its class: the
/// NSAccessibility methods first, and the legacy attribute when a method
/// answers nothing (SwiftUI's hosting view lists its children only there).
@MainActor
struct AXNode {
    let element: AnyObject
    init(_ element: Any) { self.element = element as AnyObject }

    /// The element's children as the AX server finds them.
    static func children(of element: Any) -> [Any] {
        let object = element as AnyObject
        if let children = object.accessibilityChildren?() ?? nil, !children.isEmpty { return children }
        return ((object as? NSObject)?.accessibilityAttributeValue(.children) as? [Any]) ?? []
    }

    var role: NSAccessibility.Role? { element.accessibilityRole?() ?? nil }
    var label: String? { element.accessibilityLabel?() ?? nil }
    var value: String? {
        let read: (() -> Any?)? = element.accessibilityValue
        return read?() as? String
    }
    var isEnabled: Bool { element.isAccessibilityEnabled?() ?? false }
    var parent: Any? { element.accessibilityParent?() ?? nil }
    var frame: NSRect { element.accessibilityFrame?() ?? .zero }
    func press() -> Bool { element.accessibilityPerformPress?() ?? false }

    /// True when following the parent from here reaches `window`.
    func leadsBack(to window: NSWindow) -> Bool {
        var current: Any? = parent
        for _ in 0..<64 {
            guard let object = current as AnyObject? else { return false }
            if object === window { return true }
            current = object.accessibilityParent?() ?? nil
        }
        return false
    }
}

/// Counts what a control asked of the outside world.
@MainActor
final class RecorderProbe {
    var begins = 0
    var ends = 0
    var beeps = 0
    var clears = 0
    var captured: [HotKeyCenter.Combo] = []
    var clearAllowed = true

    func attach(to control: ShortcutRecorderControl) {
        control.onBeginRecording = { [weak self] in self?.begins += 1 }
        control.onEndRecording = { [weak self] in self?.ends += 1 }
        control.beep = { [weak self] in self?.beeps += 1 }
        control.onCapture = { [weak self] combo in self?.captured.append(combo); return .bound }
        control.onClear = { [weak self] in
            guard let self, clearAllowed else { return .refusedMainNeeded }
            clears += 1
            return .cleared
        }
        control.isClearAllowed = { [weak self] in self?.clearAllowed ?? true }
    }
}

/// The six ways a recording ends (spec 6c).
enum RecordingExit: CaseIterable, CustomStringConvertible {
    case capture, delete, escape, focusLoss, windowResignKey, windowClose

    var description: String {
        switch self {
        case .capture: "capture"
        case .delete: "delete"
        case .escape: "escape"
        case .focusLoss: "focusLoss"
        case .windowResignKey: "windowResignKey"
        case .windowClose: "windowClose"
        }
    }

    /// Leave recording this way. Focus loss moves first responder to the
    /// window itself. Close closes the (never shown) window.
    @MainActor func perform(on control: ShortcutRecorderControl, in window: NSWindow) {
        typealias Kit = ShortcutRecorderTestKit
        switch self {
        case .capture: control.keyDown(with: Kit.key(kVK_ANSI_J, [.command, .option], "j"))
        case .delete: control.keyDown(with: Kit.key(kVK_Delete))
        case .escape: control.keyDown(with: Kit.key(kVK_Escape))
        case .focusLoss: window.makeFirstResponder(nil)
        case .windowResignKey:
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        case .windowClose: window.close()
        }
    }
}

/// The three ways to activate the × (spec 7a).
enum ClearButtonActivation: CaseIterable, CustomStringConvertible {
    case click, space, accessibilityPress

    var description: String {
        switch self {
        case .click: "click"
        case .space: "space"
        case .accessibilityPress: "accessibilityPress"
        }
    }

    @MainActor func perform(on button: ShortcutClearButton) {
        switch self {
        case .click: ShortcutRecorderTestKit.click(button)
        case .space: button.keyDown(with: ShortcutRecorderTestKit.key(kVK_Space, [], " "))
        case .accessibilityPress: _ = button.accessibilityPerformPress()
        }
    }
}

private let shiftCmdV = HotKeyCenter.Combo(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey | shiftKey))

extension ShortcutRecorderViewCoverageTests {

    @Suite @MainActor struct RecorderControlTests {
        typealias Kit = ShortcutRecorderTestKit

        func makeControl(_ combo: HotKeyCenter.Combo? = shiftCmdV) -> (ShortcutRecorderControl, RecorderProbe) {
            let control = ShortcutRecorderControl(combo: combo)
            let probe = RecorderProbe()
            probe.attach(to: control)
            return (control, probe)
        }

        // MARK: Recording session

        @Test func clickStartsRecordingAndEscapeEndsItKeepingTheCombo() {
            let (control, probe) = makeControl()
            control.mouseDown(with: Kit.mouseDown())
            #expect(control.isRecording)
            #expect(probe.begins == 1)

            control.keyDown(with: Kit.key(kVK_Escape))
            #expect(!control.isRecording)
            #expect(probe.ends == 1)
            #expect(control.combo == shiftCmdV)
            #expect(probe.clears == 0)
        }

        @Test(arguments: RecordingExit.allCases)
        func everyExitEndsRecordingExactlyOnce(_ exit: RecordingExit) {
            let (control, probe) = makeControl()
            let other = NSView()
            let window = Kit.window(hosting: [control, other])
            control.mouseDown(with: Kit.mouseDown())
            #expect(control.isRecording)
            #expect(probe.begins == 1)

            exit.perform(on: control, in: window)
            #expect(!control.isRecording)
            #expect(probe.ends == 1)

            // Any later exit finds no recording to end.
            for later in RecordingExit.allCases where later != exit {
                later.perform(on: control, in: window)
            }
            #expect(probe.ends == 1)
            #expect(probe.begins == 1)
        }

        @Test func leavingTheWindowEndsRecordingOnce() {
            let (control, probe) = makeControl()
            let window = Kit.window(hosting: [control])
            control.mouseDown(with: Kit.mouseDown())
            control.removeFromSuperview()
            #expect(!control.isRecording)
            #expect(probe.ends == 1)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            window.close()
            #expect(probe.ends == 1)
        }

        @Test(arguments: [kVK_Delete, kVK_ForwardDelete])
        func bareDeleteWhileRecordingClearsAndStops(_ keyCode: Int) {
            let (control, probe) = makeControl()
            control.mouseDown(with: Kit.mouseDown())
            control.keyDown(with: Kit.key(keyCode))
            #expect(probe.clears == 1)
            #expect(control.combo == nil)
            #expect(!control.isRecording)
            #expect(probe.ends == 1)
            #expect(probe.beeps == 0)
        }

        @Test func bareDeleteUnderTheGuardBeepsAndKeepsRecording() {
            let (control, probe) = makeControl()
            probe.clearAllowed = false
            control.mouseDown(with: Kit.mouseDown())
            control.keyDown(with: Kit.key(kVK_Delete))
            #expect(probe.beeps == 1)
            #expect(probe.clears == 0)
            #expect(control.combo == shiftCmdV)
            #expect(control.isRecording)
            #expect(probe.ends == 0)
        }

        @Test func commandDeleteRecordsAsACombo() {
            let (control, probe) = makeControl()
            control.mouseDown(with: Kit.mouseDown())
            control.keyDown(with: Kit.key(kVK_Delete, .command))
            let commandDelete = HotKeyCenter.Combo(keyCode: UInt32(kVK_Delete), modifiers: UInt32(cmdKey))
            #expect(probe.captured == [commandDelete])
            #expect(control.combo == commandDelete)
            #expect(probe.clears == 0)
            #expect(!control.isRecording)
        }

        @Test func otherBareKeysBeepAndKeepRecording() {
            let (control, probe) = makeControl()
            control.mouseDown(with: Kit.mouseDown())
            control.keyDown(with: Kit.key(kVK_ANSI_K, [], "k"))
            #expect(probe.beeps == 1)
            #expect(probe.captured.isEmpty)
            #expect(control.isRecording)
        }

        // MARK: Keyboard and VoiceOver

        @Test(arguments: [kVK_Space, kVK_Return])
        func spaceOrReturnOnAFocusedRecorderStartsRecording(_ keyCode: Int) {
            let (control, probe) = makeControl()
            let window = Kit.window(hosting: [control])
            window.makeFirstResponder(control)
            #expect(!control.isRecording)
            #expect(probe.begins == 0)

            control.keyDown(with: Kit.key(keyCode))
            #expect(control.isRecording)
            #expect(probe.begins == 1)
        }

        @Test func accessibilityPressStartsRecording() {
            let (control, probe) = makeControl()
            let window = Kit.window(hosting: [control])
            #expect(control.accessibilityField.accessibilityPerformPress())
            #expect(control.isRecording)
            #expect(probe.begins == 1)
            #expect(window.firstResponder === control)
        }

        @Test func shortcutFieldIsAnAccessibilityButtonWithRowLabelAndWhatItShows() {
            Kit.inLanguage(.en) {
                let (control, _) = makeControl()
                _ = Kit.window(hosting: [control])
                control.accessibilityRowLabel = "Main Menu"
                let field = control.accessibilityField
                #expect(control.accessibilityRole() == .group)
                #expect(field.isAccessibilityElement())
                #expect(field.accessibilityRole() == .button)
                #expect(field.accessibilityLabel() == "Main Menu")
                #expect(field.accessibilityValue() as? String == KeyComboFormatter.displayString(for: shiftCmdV))
                // While recording it reads what the field shows.
                _ = field.accessibilityPerformPress()
                #expect(field.accessibilityValue() as? String == "Type shortcut…")
                control.keyDown(with: Kit.key(kVK_Escape))
                control.combo = nil
                #expect(field.accessibilityValue() as? String == "Record Shortcut")
            }
        }

        @Test func keyboardFocusOnTheRecorderIsFocusOnItsShortcutField() {
            let (control, _) = makeControl()
            let window = Kit.window(hosting: [control])
            #expect(!control.accessibilityField.isAccessibilityFocused())
            window.makeFirstResponder(control)
            #expect(control.accessibilityField.isAccessibilityFocused())
            #expect(control.accessibilityFocusedUIElement as AnyObject? === control.accessibilityField)
        }

        /// The field covers the recorder but leaves clicks to it, so a click
        /// still starts recording and a click on the × still reaches the ×.
        @Test func clicksPassThroughTheShortcutFieldToTheRecorderAndTheCross() {
            let (control, _) = makeControl()
            let window = Kit.window(hosting: [control])
            let contentView = window.contentView!
            func hit(_ view: NSView) -> NSView? {
                contentView.hitTest(contentView.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), from: view))
            }
            #expect(control.accessibilityField.frame == control.bounds)
            #expect(hit(control.accessibilityField) === control)
            #expect(hit(control.clearButton) === control.clearButton)
        }

        @Test func clearButtonIsAnAccessibilityButtonCalledClearShortcut() {
            Kit.inLanguage(.en) {
                let (control, _) = makeControl()
                #expect(control.clearButton.isAccessibilityElement())
                #expect(control.clearButton.accessibilityRole() == .button)
                #expect(control.clearButton.accessibilityLabel() == "Clear Shortcut")
                control.combo = nil
                #expect(!control.clearButton.isAccessibilityElement())
            }
        }

        @Test func stringsReadInTraditionalChinese() {
            Kit.inLanguage(.zhHant) {
                let (control, _) = makeControl(nil)
                #expect(control.accessibilityField.accessibilityValue() as? String == "錄製快速鍵")
                control.combo = shiftCmdV
                #expect(control.clearButton.accessibilityLabel() == "清除快速鍵")
                #expect(control.clearButton.toolTip == "清除快速鍵")
            }
        }

        @Test func tabMovesFromRecorderToItsClearButtonThenTheNextRow() {
            let (first, firstProbe) = makeControl()
            let (second, secondProbe) = makeControl()
            let window = Kit.window(hosting: [first, second])
            first.nextKeyView = second
            window.makeFirstResponder(first)

            window.selectNextKeyView(nil)
            #expect(window.firstResponder === first.clearButton)
            window.selectNextKeyView(nil)
            #expect(window.firstResponder === second)
            // Focus alone never starts a recording.
            #expect(!first.isRecording && !second.isRecording)
            #expect(firstProbe.begins == 0 && secondProbe.begins == 0)
        }

        @Test func tabSkipsTheClearButtonWhenCleared() {
            let (first, _) = makeControl(nil)
            let (second, _) = makeControl()
            let window = Kit.window(hosting: [first, second])
            first.nextKeyView = second
            window.makeFirstResponder(first)

            window.selectNextKeyView(nil)
            #expect(window.firstResponder === second)
        }

        // MARK: Display

        @Test func clearedRecorderShowsRecordShortcutAndNoClearButton() {
            Kit.inLanguage(.en) {
                let (control, _) = makeControl(nil)
                #expect(control.displayText == "Record Shortcut")
                #expect(control.clearButton.isHidden)
            }
        }

        @Test func setRecorderShowsItsClearButton() {
            Kit.inLanguage(.en) {
                let (control, _) = makeControl()
                #expect(!control.clearButton.isHidden)
                #expect(control.clearButton.superview === control)
                #expect(control.clearButton.toolTip == "Clear Shortcut")
            }
        }

        @Test func clearingHidesTheClearButton() {
            let (control, probe) = makeControl()
            control.requestClear()
            #expect(probe.clears == 1)
            #expect(control.clearButton.isHidden)
            control.combo = shiftCmdV
            #expect(!control.clearButton.isHidden)
        }

        // MARK: Activating the ×

        typealias Activation = ClearButtonActivation

        func activate(_ button: ShortcutClearButton, by activation: Activation) {
            activation.perform(on: button)
        }

        @Test(arguments: Activation.allCases)
        func activatingTheClearButtonClearsWithoutRecording(_ activation: Activation) {
            let (control, probe) = makeControl()
            let window = Kit.window(hosting: [control])
            window.makeFirstResponder(control.clearButton)
            activate(control.clearButton, by: activation)
            #expect(probe.clears == 1)
            #expect(control.combo == nil)
            #expect(!control.isRecording)
            #expect(probe.begins == 0)
            #expect(probe.beeps == 0)
        }

        @Test(arguments: Activation.allCases)
        func activatingTheClearButtonUnderTheGuardBeepsAndKeepsTheCombo(_ activation: Activation) {
            let (control, probe) = makeControl()
            probe.clearAllowed = false
            let window = Kit.window(hosting: [control])
            window.makeFirstResponder(control.clearButton)
            activate(control.clearButton, by: activation)
            #expect(probe.beeps == 1)
            #expect(probe.clears == 0)
            #expect(control.combo == shiftCmdV)
            #expect(!control.isRecording)
            #expect(probe.begins == 0)
        }

        @Test func clearButtonIsDisabledUnderTheGuard() {
            let (control, probe) = makeControl()
            #expect(control.clearButton.isAccessibilityEnabled())
            probe.clearAllowed = false
            #expect(!control.clearButton.isAccessibilityEnabled())
        }
    }
}
