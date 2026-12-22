import Foundation
import Testing

@testable import ClipCutApp

/// The save folder on the real file system. Bookmarks are plain ones, since a test process
/// has no sandbox to be let out of.
@MainActor final class SaveFolderTests {
    let root: URL
    let standard: URL
    let clips: URL
    let defaults: UserDefaults
    let suite = "SaveFolderTests-\(UUID().uuidString)"
    var bookmarks = SaveFolderBookmarks.files(creating: [], resolving: [])
    var started: [URL] = []
    var stopped: [URL] = []

    init() throws {
        // Without links in the path, as a resolved bookmark gives it.
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        root = URL(filePath: String(cString: temporary)).appending(path: suite, directoryHint: .isDirectory)
        standard = root.appending(path: "Movies/ClipCut", directoryHint: .isDirectory)
        clips = root.appending(path: "Clips", directoryHint: .isDirectory)
        defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// A new one reads the setting again, as after a relaunch.
    func saveFolder() -> SaveFolder {
        SaveFolder(standard: standard, defaults: defaults, bookmarks: bookmarks)
    }

    @Test func isTheStandardFolderUntilOneIsChosen() {
        let folder = saveFolder()
        #expect(!folder.isChosen)
        #expect(folder.name == standard.path)
        #expect(folder.place() == .init(url: standard, skipped: nil))
    }

    @Test func aChosenFolderLastsAcrossLaunchesUntilReset() throws {
        try saveFolder().choose(clips)
        let relaunched = saveFolder()
        #expect(relaunched.isChosen)
        #expect(relaunched.name == clips.path)
        #expect(relaunched.place().url.path == clips.path)
        #expect(relaunched.place().skipped == nil)

        relaunched.reset()
        #expect(defaults.object(forKey: SaveFolder.key) == nil)
        #expect(saveFolder().place().url == standard)
    }

    @Test func choosingTheStandardFolderIsAReset() throws {
        let folder = saveFolder()
        try folder.choose(clips)
        try folder.choose(standard)
        #expect(!folder.isChosen)
    }

    @Test func aMissingFolderIsSkippedAndTriedAgainNextTime() throws {
        try saveFolder().choose(clips)
        let away = root.appending(path: "away", directoryHint: .isDirectory)
        // Gone, not moved: a bookmark would follow a folder that was moved.
        try FileManager.default.removeItem(at: clips)
        let folder = saveFolder()
        let missing = SaveFolder.Place(url: standard, skipped: clips)
        #expect(folder.place() == missing)
        #expect(folder.isChosen)

        // A file in its place is no folder.
        try Data().write(to: clips)
        #expect(folder.place() == missing)
        try FileManager.default.moveItem(at: clips, to: away)

        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        #expect(folder.place().url.path == clips.path)
        #expect(folder.place().skipped == nil)
    }

    @Test func aRenamedFolderIsFollowed() throws {
        try saveFolder().choose(clips)
        let renamed = root.appending(path: "Work clips", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: clips, to: renamed)
        let folder = saveFolder()
        #expect(folder.place().url.path == renamed.path)
        #expect(folder.name == renamed.path)
    }

    @Test func aFolderInTheTrashIsMissing() throws {
        try saveFolder().choose(clips)
        let trash = root.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: clips, to: trash.appending(path: "Clips"))
        // Named as it was in the setting, not by its place in the Trash.
        #expect(saveFolder().place() == .init(url: standard, skipped: clips))
        #expect(SaveFolder.isInTrash(URL(filePath: "/Volumes/Spare/.Trashes/501/Clips")))
        #expect(!SaveFolder.isInTrash(URL(filePath: "/Users/someone/Trash/Clips")))
    }

    @Test func aFolderThatCannotBeWrittenToIsSkipped() throws {
        try saveFolder().choose(clips)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: clips.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: clips.path) }
        #expect(saveFolder().place() == .init(url: standard, skipped: clips))
    }

    @Test func aStaleBookmarkIsMadeAgain() throws {
        try saveFolder().choose(clips)
        let resolve = bookmarks.resolve
        bookmarks.resolve = { (try resolve($0).folder, true) }
        bookmarks.make = { _ in Data("again".utf8) }
        #expect(saveFolder().place().skipped == nil)
        #expect(defaults.dictionary(forKey: SaveFolder.key)?["bookmark"] as? Data == Data("again".utf8))

        // One that can't be made again still leads to the folder this time.
        bookmarks.resolve = { [clips] _ in (clips, true) }
        bookmarks.make = { _ in throw CocoaError(.fileReadUnknown) }
        #expect(saveFolder().place().skipped == nil)
        #expect(defaults.dictionary(forKey: SaveFolder.key)?["bookmark"] as? Data == Data("again".utf8))
    }

    @Test func accessToAFolderIsKeptWhileAnotherIsChosen() throws {
        bookmarks.startAccess = { [unowned self] in
            started.append($0); return true
        }
        bookmarks.stopAccess = { [unowned self] in stopped.append($0) }
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let folder = saveFolder()
        try folder.choose(clips)
        _ = folder.place()
        #expect(started.map(\.path) == [clips.path])
        try folder.choose(other)
        _ = folder.place()
        #expect(started.map(\.path) == [clips.path, other.path])
        #expect(stopped.isEmpty)
        // Started again for the next recording, then the earlier one ends.
        _ = folder.place()
        #expect(started.count == 3)
        #expect(stopped.map(\.path) == [other.path])
    }

    @Test func aChoiceThatFailsLeavesTheSettingAsItWas() throws {
        try saveFolder().choose(clips)
        bookmarks.make = { _ in throw CocoaError(.fileReadNoPermission) }
        let folder = saveFolder()
        #expect(throws: CocoaError.self) { try folder.choose(root) }
        #expect(folder.name == clips.path)
    }

    @Test func aDamagedSettingCountsAsNone() {
        defaults.set(["path": "/Volumes/Spare"], forKey: SaveFolder.key)
        #expect(saveFolder().place() == .init(url: standard, skipped: nil))
        defaults.set("nonsense", forKey: SaveFolder.key)
        #expect(!saveFolder().isChosen)
    }

    @Test func aBookmarkThatLeadsToTheWholeDiskIsMissing() throws {
        try saveFolder().choose(clips)
        bookmarks.resolve = { _ in (URL(filePath: "/"), false) }
        bookmarks.startAccess = { [unowned self] in
            started.append($0); return true
        }
        #expect(saveFolder().place() == .init(url: standard, skipped: clips))
        #expect(started.isEmpty)
    }

    @Test func aLinkInTheFoldersPlaceIsMissing() throws {
        try saveFolder().choose(clips)
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: clips, to: other)
        try FileManager.default.createSymbolicLink(at: clips, withDestinationURL: other)
        bookmarks.resolve = { [clips] _ in (clips, false) }
        #expect(saveFolder().place() == .init(url: standard, skipped: clips))
    }

    @Test func aFolderPickedThroughALinkIsKeptAsWhatItLeadsTo() throws {
        let link = root.appending(path: "Link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: clips)
        let folder = saveFolder()
        try folder.choose(link)
        #expect(folder.place().skipped == nil)
        #expect(folder.place().url.lastPathComponent == "Clips")
    }
}
