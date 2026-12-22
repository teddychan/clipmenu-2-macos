import AppKit
import Testing
@testable import ClipMenu

/// A stand-in for the menu-bar item. `restoredHidden` is how AppKit can hand
/// one back (its visibility is saved under the autosave name); `staysHidden`
/// refuses every reveal, like an item macOS won't show. `userHides()` is a
/// ⌘-drag out of the menu bar. Every real change of `isVisible` reports through
/// `visibilityDidChange`, as KVO does for the real item.
@MainActor
final class FakeStatusItem: StatusItemHandle {
    var menu: NSMenu?
    var visibilityDidChange: (@MainActor () -> Void)?
    var staysHidden: Bool
    /// Shows for a moment on every reveal, then hides again.
    var hidesAgainOnReveal = false
    /// How many times something set `isVisible` to true.
    private(set) var reveals = 0
    private var visible: Bool

    init(restoredHidden: Bool = false, staysHidden: Bool = false) {
        self.visible = !restoredHidden && !staysHidden
        self.staysHidden = staysHidden
    }

    var isVisible: Bool {
        get { visible }
        set {
            if newValue { reveals += 1 }
            apply(newValue && !staysHidden)
            if newValue && hidesAgainOnReveal { apply(false) }
        }
    }

    func userHides() { apply(false) }

    private func apply(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        visibilityDidChange?()
    }
}

/// Hands out fake items and counts them, in place of NSStatusBar.system.
@MainActor
final class FakeStatusBar {
    var restoredHidden = false
    var staysHidden = false
    private(set) var items: [FakeStatusItem] = []
    var item: FakeStatusItem? { items.last }

    func make() -> StatusItemHandle {
        let item = FakeStatusItem(restoredHidden: restoredHidden, staysHidden: staysHidden)
        items.append(item)
        return item
    }

    func controller() -> StatusItemController {
        StatusItemController(makeItem: { self.make() })
    }
}

// StatusItemController on fake items (#174 way-in invariant): only an item that
// is actually visible counts as a way in, and installing reveals a retained
// hidden item. No real status item is created.
@MainActor
@Suite struct StatusItemControllerCoverageTests {

    @Test func updateBeforeInstallIsANoOp() {
        let bar = FakeStatusBar()
        let controller = bar.controller()
        controller.update(menu: NSMenu())
        #expect(bar.items.isEmpty)
        #expect(!controller.isVisible)
    }

    @Test func installAttachesAMenuAndCreatesOneItem() {
        let bar = FakeStatusBar()
        let controller = bar.controller()
        let menu = NSMenu()
        #expect(controller.install(menu: menu))
        #expect(controller.install(menu: NSMenu()))
        #expect(bar.items.count == 1)
        #expect(bar.item?.menu === menu)
        #expect(controller.isVisible)
    }

    @Test func updateAfterInstallSwapsTheMenu() {
        let bar = FakeStatusBar()
        let controller = bar.controller()
        controller.install(menu: NSMenu())
        let replacement = NSMenu()
        controller.update(menu: replacement)
        #expect(bar.item?.menu === replacement)
    }

    @Test func anItemRestoredHiddenIsRevealedOnInstall() {
        let bar = FakeStatusBar()
        bar.restoredHidden = true
        let controller = bar.controller()
        #expect(controller.install(menu: NSMenu()))
        #expect(bar.item?.isVisible == true)
        #expect(controller.isVisible)
    }

    @Test func aRetainedItemTheUserHidIsNotAWayInUntilRevealed() {
        let bar = FakeStatusBar()
        let controller = bar.controller()
        controller.install(menu: NSMenu())
        bar.item?.userHides()
        #expect(!controller.isVisible)

        #expect(controller.install(menu: NSMenu()))
        #expect(bar.items.count == 1)
        #expect(bar.item?.isVisible == true)
        #expect(controller.isVisible)
    }

    @Test func anItemThatStaysHiddenReportsNotVisible() {
        let bar = FakeStatusBar()
        bar.staysHidden = true
        let controller = bar.controller()
        #expect(!controller.install(menu: NSMenu()))
        #expect(bar.items.count == 1)
        #expect(!controller.isVisible)
    }

    @Test func visibilityChangesAreReportedOnHideAndOnShow() {
        let bar = FakeStatusBar()
        let controller = bar.controller()
        var seen: [Bool] = []
        controller.onVisibilityChange = { seen.append($0) }
        controller.install(menu: NSMenu())
        #expect(seen.isEmpty)   // created visible: no change

        bar.item?.userHides()
        controller.install(menu: NSMenu())
        #expect(seen == [false, true])
    }
}
