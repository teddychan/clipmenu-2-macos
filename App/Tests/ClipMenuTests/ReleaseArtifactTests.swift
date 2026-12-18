import Foundation
import Testing

@Suite struct ReleaseArtifactTests {
    private let app = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func info(_ url: URL) throws -> [String: Any] {
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(plist as? [String: Any])
    }

    @Test func releaseFeedPointsToTheCheckedInAppcast() throws {
        let source = try info(app.appending(path: "Info.plist"))
        let path = "docs/clipmenu-2/appcast.xml"
        let base = "https://raw.githubusercontent.com/teddychan/clipmenu-2-macos/main/"
        #expect(source["SUFeedURL"] as? String == base + path)
        let key = try #require(source["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: key)?.count == 32)

        let feed = try XMLDocument(contentsOf: app.deletingLastPathComponent().appending(path: path), options: [])
        let items = try feed.nodes(forXPath: "/rss/channel/item").compactMap { $0 as? XMLElement }
        try #require(!items.isEmpty)
        let namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        let target = try #require(source["CFBundleShortVersionString"] as? String)
        try #require(target.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil)
        for item in items {
            let build = try #require(item.elements(forLocalName: "version", uri: namespace).first?.stringValue)
            let version = try #require(item.elements(forLocalName: "shortVersionString", uri: namespace).first?.stringValue)
            #expect((Int(build) ?? 0) > 0)
            #expect(version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil)
            // Release preparation bumps the plist before publishing the next feed.
            #expect(version.compare(target, options: .numeric) != .orderedDescending)
            #expect(item.elements(forName: "title").first?.stringValue == version)
            let enclosure = try #require(item.elements(forName: "enclosure").first)
            let url = try #require(enclosure.attribute(forName: "url")?.stringValue)
            #expect(url.hasSuffix("/v\(version)/ClipMenu-2-v\(version).zip"))
        }
    }

    private func output(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = pipe
        process.standardError = errorPipe
        try process.run()
        // Drain standard error on another thread so a full pipe never blocks the child.
        nonisolated(unsafe) var errorData = Data()
        let done = DispatchSemaphore(value: 0)
        Thread {
            errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }.start()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        process.waitUntilExit()
        let error = String(decoding: errorData, as: UTF8.self)
        try #require(process.terminationStatus == 0, "\(executable) \(arguments) failed: \(error)")
        return data
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CLIPMENU_DEBUG_EXPORT"] != nil,
                   "Set CLIPMENU_DEBUG_EXPORT to the run-debug.sh --build-only output directory"))
    func signedDebugExportMatchesCheckoutAndZip() throws {
        let path = try #require(ProcessInfo.processInfo.environment["CLIPMENU_DEBUG_EXPORT"])
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        let name = "ClipMenu 2 Debug"
        let bundle = folder.appending(path: name + ".app")
        let contents = bundle.appending(path: "Contents")
        let source = try info(app.appending(path: "Info.plist"))
        let built = try info(contents.appending(path: "Info.plist"))
        #expect(built["CFBundleIdentifier"] as? String == "com.dragonapp.clipmenu-2.debug")
        #expect(built["CFBundleName"] as? String == name)
        #expect(built["CFBundleDisplayName"] as? String == name)
        #expect(built["CFBundleExecutable"] as? String == "ClipMenu")
        #expect(built["CFBundlePackageType"] as? String == "APPL")
        #expect(built["LSUIElement"] as? Bool == true)
        #expect(built["DragonBuildChannel"] as? String == "Debug")
        #expect(built["SUFeedURL"] == nil)
        #expect(built["SUEnableAutomaticChecks"] as? Bool == false)
        let version = try #require(built["CFBundleShortVersionString"] as? String)
        #expect(version == source["CFBundleShortVersionString"] as? String)
        let count = try output("/usr/bin/git", ["-C", app.path, "rev-list", "--count", "HEAD"])
        let date = try output("/usr/bin/git", ["-C", app.path, "log", "-1", "--format=%cI"])
        #expect(built["CFBundleVersion"] as? String == String(decoding: count, as: UTF8.self).trimmingCharacters(in: .newlines))
        #expect(built["DragonCommitDate"] as? String == String(decoding: date, as: UTF8.self).trimmingCharacters(in: .newlines))

        // codesign reads a separate -R argument as a file path; inline text must follow "-R=".
        let requirement = #"identifier "com.dragonapp.clipmenu-2.debug" and certificate leaf = H"975B9679A2F7EB512FE55179AEDC160C2008BA8D""#
        _ = try output("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + requirement, bundle.path])
        let zip = folder.appending(path: name + ".zip").path
        _ = try output("/usr/bin/unzip", ["-tq", zip])
        let listing = try output("/usr/bin/unzip", ["-Z1", zip])
        let entries = String(decoding: listing, as: UTF8.self).split(separator: "\n")
        let root = name + ".app/"
        #expect(entries.allSatisfy { $0.hasPrefix(root) || $0.hasPrefix("__MACOSX/") })
        for file in ["Info.plist", "MacOS/ClipMenu", "_CodeSignature/CodeResources", "Resources/AppIcon.icns",
                     "Resources/ClipMenu_ClipMenu.bundle/Contents/Resources/MenuBarIcon.pdf",
                     "Resources/DragonKit_DragonKit.bundle/Contents/Resources/en.lproj/DragonKit.strings",
                     "Frameworks/Sparkle.framework/Versions/B/Sparkle"] {
            let archived = try output("/usr/bin/unzip", ["-p", zip, root + "Contents/" + file])
            let original = try Data(contentsOf: contents.appending(path: file))
            #expect(!original.isEmpty && archived == original, "Missing or changed \(file)")
        }
    }
}
