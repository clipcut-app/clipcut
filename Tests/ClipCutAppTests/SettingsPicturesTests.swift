import AppKit
import Foundation
import Testing

@testable import ClipCutApp

/// TEMPORARY, not for merging: prints pictures of the Settings window to the log.
@MainActor struct SettingsPicturesTests {
    func draw(_ name: String, chosen path: String?, missing: Bool) async throws {
        let suite = "SettingsPictures-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if let path {
            defaults.set(["bookmark": Data("x".utf8), "path": path], forKey: SaveFolder.key)
        }
        let temporary = FileManager.default.temporaryDirectory
        let bookmarks = SaveFolderBookmarks(
            make: { _ in Data("x".utf8) },
            resolve: { _ in
                if missing { throw CocoaError(.fileNoSuchFile) }
                return (temporary, false)
            }, startAccess: { _ in false }, stopAccess: { _ in })
        let folder = SaveFolder(defaults: defaults, bookmarks: bookmarks)
        let settings = SettingsWindowController(model: SettingsModel(folder: folder))
        // One that is there would be renamed to where the bookmark leads.
        if missing { await settings.model.refresh() }
        let window = settings.makeWindow()
        let view = try #require(window.contentView)
        for _ in 0..<10 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        if let out = ProcessInfo.processInfo.environment["CLIPCUT_GOLDEN_FAILURES"] {
            try FileManager.default.createDirectory(at: URL(filePath: out), withIntermediateDirectories: true)
            let data = try #require(picture.representation(using: .png, properties: [:]))
            try data.write(to: URL(filePath: out).appending(path: "settings-\(name).actual.png"))
        }
        print("settings-\(name): \(view.bounds.size)")
    }

    @Test func pictures() async throws {
        try await draw("standard", chosen: nil, missing: false)
        try await draw("chosen", chosen: "/Volumes/Archive/Clips", missing: false)
        try await draw("missing", chosen: "/Volumes/Archive/Clips", missing: true)
        let long = "/Volumes/Archive/2026/Clients/Northwind/Onboarding recordings for the spring release"
        try await draw("long", chosen: long, missing: false)
        try await draw("long-missing", chosen: long, missing: true)
        Issue.record("Not a failure: this prints the pictures above.")
    }
}
