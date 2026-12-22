import AppKit

// Owns the menu-bar NSStatusItem and its menu.
// Legacy MenuController
// status-item code, MenuController.m:1236-1316). The status item displays the
// Main menu (MenuController.m:1314); the 13 icon styles are a later row.

/// What StatusItemController needs from a menu-bar item. The real one wraps
/// NSStatusItem; tests use a fake, so no test creates a real status item.
/// `visibilityDidChange` fires whenever `isVisible` really changes, including
/// when the user ⌘-drags the item out of the menu bar.
@MainActor
protocol StatusItemHandle: AnyObject {
    var isVisible: Bool { get set }
    var menu: NSMenu? { get set }
    var visibilityDidChange: (@MainActor () -> Void)? { get set }
}

@MainActor
final class StatusItemController {
    private let makeItem: @MainActor () -> StatusItemHandle
    private var statusItem: StatusItemHandle?
    private var lastReportedVisible: Bool?

    /// Called with the new value whenever the item's visibility changes.
    var onVisibilityChange: (@MainActor (Bool) -> Void)?

    init(makeItem: @escaping @MainActor () -> StatusItemHandle = SystemStatusItem.make) {
        self.makeItem = makeItem
    }

    /// True only while the item is in the menu bar and visible. AppKit saves an
    /// item's visibility under its autosave name and can hand it back hidden, and
    /// the user can drag it out, so a retained item is not enough. The Main Menu
    /// guard reads this, never the showStatusItem preference.
    var isVisible: Bool { statusItem?.isVisible == true }

    /// Put the item in the menu bar: create it if needed (with `menu`) and
    /// reveal it if it is hidden. Returns whether it is visible now.
    @discardableResult
    func install(menu: @autoclosure () -> NSMenu) -> Bool {
        let item: StatusItemHandle
        if let existing = statusItem {
            item = existing
        } else {
            item = makeItem()
            item.menu = menu()
            lastReportedVisible = item.isVisible
            item.visibilityDidChange = { [weak self] in self?.visibilityChanged() }
            statusItem = item
        }
        if !item.isVisible { item.isVisible = true }
        return item.isVisible
    }

    /// Swap the installed item's menu (e.g. rebuilt with new localized titles
    /// after a live language change). No-op when the item isn't installed.
    func update(menu: NSMenu) {
        statusItem?.menu = menu
    }

    /// The app's wiring (App.swift, and the tests): this item is the bindings'
    /// menu-bar way in, created with `menu`, and every change in its visibility
    /// goes to the bindings, which refresh and repair the way in.
    /// The gateway holds this controller strongly (the controller holds the
    /// bindings weakly), so a recorder that outlives Settings still reaches it.
    func connect(to bindings: MenuHotKeyBindings, menu: @escaping @MainActor () -> NSMenu) {
        bindings.wayIn = WayInGateway(
            isIconVisible: { self.isVisible },
            revealIcon: { [weak bindings] in
                let visible = self.install(menu: menu())
                bindings?.changed()
                return visible
            })
        onVisibilityChange = { [weak bindings] _ in bindings?.iconVisibilityChanged() }
    }

    private func visibilityChanged() {
        let visible = isVisible
        guard visible != lastReportedVisible else { return }
        lastReportedVisible = visible
        onVisibilityChange?(visible)
    }
}

/// The real menu-bar item: an NSStatusItem from NSStatusBar.system, its
/// visibility observed by KVO.
@MainActor
final class SystemStatusItem: StatusItemHandle {
    private let item: NSStatusItem
    private var observation: NSKeyValueObservation?
    var visibilityDidChange: (@MainActor () -> Void)?

    static func make() -> StatusItemHandle { SystemStatusItem() }

    private init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Give the item a stable, named autosave identity (Apple's recommendation)
        // rather than AppKit's auto-generated "Item-0". macOS persists a status
        // item's menu-bar position under "NSStatusItem Preferred Position <name>";
        // the anonymous "Item-0" slot can be left corrupted/off-screen by a
        // menu-bar manager (e.g. Ice) and then survives restarts, hiding the icon.
        // A named key isolates us from that stale state.
        //
        // The identity is namespaced by bundle id, not a shared constant. On macOS 26
        // "Allow in the Menu Bar" (System Settings › Control Center) keys an item's
        // show/hide state by this autosave name AND lists each item under its
        // "responsible" launching app. A debug build (com.dragonapp.clipmenu-2.debug)
        // that a coding agent compiles and runs gets its item attributed to that agent
        // (Codex, Claude Code, …); if it shared the release build's autosave name,
        // toggling the agent's row would also hide the installed release icon — because
        // both write the same shared show/hide flag. Per-bundle-id names keep release
        // and debug builds independent. Changing this string also forces macOS to
        // re-place the item fresh, escaping any stale/off-screen slot (the WindowServer's
        // menu-bar layout memory survives defaults deletes and ControlCenter restarts).
        //
        // AppKit also saves the item's visibility under this name, so the item can
        // come back hidden; StatusItemController reveals it.
        let bundleID = Bundle.main.bundleIdentifier ?? "com.dragonapp.clipmenu-2"
        item.autosaveName = "ClipMenuMainStatusItem-\(bundleID)"
        if let button = item.button {
            // Fall back to a text title if the icon can't be loaded, so the
            // status item never renders zero-width / invisible.
            if let image = Self.menuBarImage() {
                button.image = image
            } else {
                button.title = "✄"
            }
            button.toolTip = AppInfo.displayName
        }
        observation = item.observe(\.isVisible) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.visibilityDidChange?() }
            } else {
                DispatchQueue.main.async { self?.visibilityDidChange?() }
            }
        }
    }

    var isVisible: Bool {
        get { item.isVisible }
        set { item.isVisible = newValue }
    }

    var menu: NSMenu? {
        get { item.menu }
        set { item.menu = newValue }
    }

    /// The bundled menu-bar icon (paperlist clipboard): a vector PDF template
    /// drawn at the standard 18pt status-bar height. A PDF keeps the glyph crisp
    /// at any display scale (Apple's recommendation for status items); template
    /// mode lets macOS tint it for light/dark menu bars and the highlighted state.
    private static func menuBarImage() -> NSImage? {
        guard let url = AppResources.bundle.url(forResource: "MenuBarIcon", withExtension: "pdf"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }
}
