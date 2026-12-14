import AppKit
import Carbon.HIToolbox
import DragonKit
import SwiftData
import Testing
@testable import ClipMenu

@MainActor @Suite
struct ReleaseInteractionTests {
    @Test func pollDropsRacingWriteAndReadsNextChangeOnce() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var last = board.changeCount
        func poll(_ duringRead: () -> Void = {}) -> String? {
            PasteboardMonitor.readChange(lastChangeCount: &last, changeCount: { board.changeCount }) {
                duringRead()
                return PasteboardReader.snapshot(from: board, store: ["String": true])
            }?.stringValue
        }
        board.clearContents()
        try #require(board.setString("first", forType: .string))
        let raced = poll {
            board.clearContents()
            board.setString("replacement", forType: .string)
        }
        #expect(raced == nil)
        #expect(poll() == "replacement")
        #expect(poll() == nil)
    }

    @Test func newFolderAndSnippetPersistWithDefaultLabels() throws {
        let container = try ModelContainer(for: Folder.self, Snippet.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let folder = SnippetEditorView.insertFolder(in: context, alongside: [])
        try context.save()
        _ = SnippetEditorView.insertSnippet(in: context, folder: folder)
        try context.save()
        let reopened = ModelContext(container)
        let folders = try reopened.fetch(FetchDescriptor<Folder>())
        #expect(folders.map(\.title) == [L("untitled folder")])
        #expect(folders.first?.snippets?.map(\.title) == [L("untitled snippet")])
    }

    @Test func quitWritesLatestSettingsOnlyWithAutomaticBackupEnabled() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let folder = URL.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        defaults.set(folder.path, forKey: PreferenceKeys.backupFolderPath)
        defaults.set(false, forKey: PreferenceKeys.automaticBackupEnabled)
        let file = folder.appending(path: "ClipMenu-Settings.plist")
        SettingsSidecar.writeOnQuit(from: defaults)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        defaults.set(true, forKey: PreferenceKeys.automaticBackupEnabled)
        defaults.set(false, forKey: PreferenceKeys.inputPasteCommand)
        SettingsSidecar.writeOnQuit(from: defaults)
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        #expect((plist as? [String: Any])?["inputPasteCommand"] as? Bool == false)
    }

    @Test func dispatchesOnlyThePressedShortcutUntilUnregistered() {
        var fired: [String] = []
        let center = HotKeyCenter(handlers: [
            1: { fired.append("main") }, 2: { fired.append("history") }, 3: { fired.append("snippets") }
        ])
        center.handle(id: 2)
        center.unregister(2)
        center.handle(id: 2)
        center.handle(id: 99)
        center.handle(id: 3)
        center.handle(id: 1)
        center.unregisterAll()
        center.handle(id: 1)
        #expect(fired == ["history", "snippets", "main"])
    }

    @Test func legacyShortcutNamesRequireIntegerCarbonFields() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "hotKeys")
        defer { defaults.set(saved, forKey: "hotKeys") }
        let menus: [(MainMenuController.MenuHotKey, String)] = [
            (.main, "ClipMenu"), (.history, "HistoryMenu"), (.snippets, "SnippetsMenu")
        ]
        for (menu, name) in menus {
            defaults.set([name: ["keyCode": 9, "modifiers": 6912]], forKey: "hotKeys")
            let custom = HotKeyCenter.Combo(keyCode: 9, modifiers: UInt32(cmdKey | controlKey | optionKey | shiftKey))
            #expect(MainMenuController.shared.currentCombo(for: menu) == custom)
            let malformed: [[String: Any]] = [
                ["keyCode": "9", "modifiers": 6912],
                ["keyCode": 9, "modifiers": "6912"],
                ["keyCode": 9.5, "modifiers": 6912],
                ["keyCode": 9]
            ]
            for entry in malformed {
                defaults.set([name: entry], forKey: "hotKeys")
                #expect(MainMenuController.shared.currentCombo(for: menu) == menu.defaultCombo)
            }
        }
    }

    @Test func selectingOlderClipCopiesBeforeOneCommandVAndReordersHistory() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let container = try ModelContainer(for: ClipRecord.self, ClipImage.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = ClipStore(modelContainer: container)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        func capture() async throws {
            let snapshot = try #require(PasteboardReader.snapshot(from: board, store: ["String": true]))
            await store.capture(snapshot, defaults: UserDefaults(suiteName: suite)!)
        }
        let newestFirst = FetchDescriptor<ClipRecord>(sortBy: [SortDescriptor(\.lastUsedDate, order: .reverse)])
        for text in ["A", "B"] {
            board.clearContents()
            try #require(board.setString(text, forType: .string))
            try await capture()
        }
        let menu = ModelContext(container)
        let before = try menu.fetch(newestFirst)
        try #require(before.map(\.stringValue) == ["B", "A"])
        let created = before[1].createdDate
        let lastUsed = before[1].lastUsedDate
        var events: [CGEvent] = []
        let pasted = Paster.paste(before[1], to: board, channel: .direct, defaults: defaults,
                                  trusted: { true }, post: { event in
            #expect(board.string(forType: .string) == "A")
            events.append(event)
        })
        #expect(pasted)
        #expect(events.map(\.type) == [.keyDown, .keyUp])
        for event in events {
            #expect(event.flags == .maskCommand)
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == 9)
        }
        try await capture()
        let reopened = ModelContext(container)
        let after = try reopened.fetch(newestFirst)
        try #require(after.map(\.stringValue) == ["A", "B"])
        #expect(after[0].createdDate == created)
        #expect(after[0].lastUsedDate > lastUsed)
    }

    @Test func blockedPasteStillCopiesWithoutPosting() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (channel, enabled) in [(DistributionChannel.direct, false), (.direct, true), (.appStore, true)] {
            defaults.set(enabled, forKey: PreferenceKeys.inputPasteCommand)
            board.clearContents()
            let clip = ClipRecord(typeIdentifiers: ["String"], stringValue: "A", contentHash: 1)
            var prompts = 0
            let pasted = Paster.paste(clip, to: board, channel: channel, defaults: defaults,
                trusted: { prompts += 1; return false }, post: { _ in Issue.record("Unexpected paste") })
            #expect(!pasted)
            #expect(prompts == (channel == .direct && enabled ? 1 : 0))
            #expect(board.string(forType: .string) == "A")
        }
    }
}
