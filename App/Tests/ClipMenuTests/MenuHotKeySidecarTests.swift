import Testing
import Foundation
@testable import ClipMenu

// A restored settings sidecar (#174, Testing Decisions 6b): its `hotKeys` goes
// through the same validation as the live preference, so a bad entry reads as
// the default without trapping and a cleared entry comes back cleared, all the
// way through the launch/restore repair path.

@Suite @MainActor
struct MenuHotKeySidecarTests {

    private func restore(_ hotKeys: [String: Any], into h: WayInHarness) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sidecar-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try PropertyListSerialization.data(
            fromPropertyList: [PreferenceKeys.hotKeys: hotKeys], format: .binary, options: 0)
        try data.write(to: url)
        #expect(SettingsSidecar.read(from: url, into: h.defaults))
    }

    @Test func invalidRestoredEntriesReadAsTheDefaultWithoutTrapping() throws {
        let bad: [[String: Any]] = [
            ["keyCode": -1, "modifiers": 768],
            ["keyCode": 128, "modifiers": 768],
            ["keyCode": Int(UInt32.max) + 1, "modifiers": 768],
            ["keyCode": 9, "modifiers": Int(UInt32.max) + 1],
            ["keyCode": 9, "modifiers": 768 | 1],
            ["cleared": 2],
            ["cleared": 0],
            ["keyCode": "9", "modifiers": 768],
        ]
        for entry in bad {
            let h = WayInHarness()
            try restore(["HistoryMenu": entry], into: h)
            #expect(h.bindings.currentCombo(for: .history) == HK.history, "\(entry)")
            h.bindings.loadAndRepair()
            #expect(h.registrar.held[.history] == HK.history, "\(entry)")
        }
    }

    @Test func restoredClearedEntryStaysCleared() throws {
        let h = WayInHarness()
        try restore(["SnippetsMenu": ["cleared": 1], "HistoryMenu": HK.plist(HK.altK)], into: h)

        h.bindings.loadAndRepair()
        #expect(h.bindings.isCleared(.snippets))
        #expect(h.registrar.held[.snippets] == nil)
        #expect(h.registrar.held[.history] == HK.altK)
        #expect(h.registrar.held[.main] == HK.main)
    }

    @Test func pre2_25SidecarRestoresAsBefore() throws {
        let h = WayInHarness()
        let legacy: [String: Any] = ["ClipMenu": HK.plist(HK.altJ), "SnippetsMenu": HK.plist(HK.altK)]
        try restore(legacy, into: h)

        h.bindings.loadAndRepair()
        #expect(h.registrar.held == [.main: HK.altJ, .history: HK.history, .snippets: HK.altK])
        #expect(NSDictionary(dictionary: h.defaults.dictionary(forKey: PreferenceKeys.hotKeys) ?? [:])
            .isEqual(to: legacy))
    }
}
