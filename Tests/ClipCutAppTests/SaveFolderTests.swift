import Foundation
import Synchronization
import Testing

@testable import ClipCutApp

/// What the bookmark calls were given, from whichever thread they ran on.
private final class Log: Sendable {
    private let entries = Mutex<[String]>([])
    var paths: [String] { entries.withLock { $0 } }
    func add(_ path: String) { entries.withLock { $0.append(path) } }
}

/// Whether a folder's disk is asleep, for tests that change it while a look is going.
private final class Disk: Sendable {
    private let asleep = Mutex(true)
    var isAsleep: Bool { asleep.withLock { $0 } }
    func wake() { asleep.withLock { $0 = false } }
}

/// The folder a test asks, for the limit that it is made with.
@MainActor private final class Asked {
    var folder: SaveFolder?
}

/// The save folder on the real file system. Bookmarks are plain ones, since a test process
/// has no sandbox to be let out of.
@MainActor final class SaveFolderTests {
    let root: URL
    let standard: URL
    let clips: URL
    let defaults: UserDefaults
    let suite = "SaveFolderTests-\(UUID().uuidString)"
    var bookmarks = SaveFolderBookmarks.files(creating: [], resolving: [])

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

    /// Waits until it is cancelled.
    nonisolated static let noLimit: @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(86_400)) }

    /// A new one reads the setting again, as after a relaunch. It waits for the folder
    /// however slow the machine is, unless a test is about the limit.
    func saveFolder(limit: @escaping @Sendable () async -> Void = SaveFolderTests.noLimit) -> SaveFolder {
        SaveFolder(standard: standard, defaults: defaults, bookmarks: bookmarks, limit: limit)
    }

    private func logAccess() -> (started: Log, stopped: Log) {
        let (started, stopped) = (Log(), Log())
        bookmarks.startAccess = {
            started.add($0.path)
            return true
        }
        bookmarks.stopAccess = { stopped.add($0.path) }
        return (started, stopped)
    }

    @Test func isTheStandardFolderUntilOneIsChosen() async {
        let folder = saveFolder()
        #expect(!folder.isChosen)
        #expect(folder.name.full == standard.path)
        #expect(await folder.place() == .init(url: standard, skipped: nil))
    }

    @Test func aChosenFolderLastsAcrossLaunchesUntilReset() async throws {
        try await saveFolder().choose(clips)
        let relaunched = saveFolder()
        #expect(relaunched.isChosen)
        #expect(relaunched.name.full == clips.path)
        #expect(await relaunched.place().url.path == clips.path)
        #expect(await relaunched.place().skipped == nil)

        relaunched.reset()
        #expect(defaults.object(forKey: SaveFolder.key) == nil)
        #expect(await saveFolder().place().url == standard)
    }

    @Test func choosingTheStandardFolderIsAReset() async throws {
        let folder = saveFolder()
        try await folder.choose(clips)
        try await folder.choose(standard)
        #expect(!folder.isChosen)
    }

    @Test func aMissingFolderIsSkippedAndTriedAgainNextTime() async throws {
        try await saveFolder().choose(clips)
        let away = root.appending(path: "away", directoryHint: .isDirectory)
        // Gone, not moved: a bookmark would follow a folder that was moved.
        try FileManager.default.removeItem(at: clips)
        let folder = saveFolder()
        let missing = SaveFolder.Place(url: standard, skipped: clips)
        #expect(await folder.place() == missing)
        #expect(folder.isChosen)

        // A file in its place is no folder.
        try Data().write(to: clips)
        #expect(await folder.place() == missing)
        try FileManager.default.moveItem(at: clips, to: away)

        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        #expect(await folder.place().url.path == clips.path)
        #expect(await folder.place().skipped == nil)
    }

    @Test func aRenamedFolderIsFollowed() async throws {
        try await saveFolder().choose(clips)
        let renamed = root.appending(path: "Work clips", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: clips, to: renamed)
        let folder = saveFolder()
        #expect(await folder.place().url.path == renamed.path)
        #expect(folder.name.full == renamed.path)
    }

    @Test func aFolderInTheTrashIsMissing() async throws {
        try await saveFolder().choose(clips)
        let trash = root.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: clips, to: trash.appending(path: "Clips"))
        // Named as it was in the setting, not by its place in the Trash.
        #expect(await saveFolder().place() == .init(url: standard, skipped: clips))
        #expect(SaveFolderBookmarks.isInTrash(URL(filePath: "/Volumes/Spare/.Trashes/501/Clips")))
        #expect(!SaveFolderBookmarks.isInTrash(URL(filePath: "/Users/someone/Trash/Clips")))
    }

    @Test func aFolderThatCannotBeWrittenToIsSkipped() async throws {
        try await saveFolder().choose(clips)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: clips.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: clips.path) }
        #expect(await saveFolder().place() == .init(url: standard, skipped: clips))
    }

    @Test func aStaleBookmarkIsMadeAgain() async throws {
        try await saveFolder().choose(clips)
        let resolve = bookmarks.resolve
        bookmarks.resolve = { (try resolve($0).folder, true) }
        bookmarks.make = { _ in Data("again".utf8) }
        #expect(await saveFolder().place().skipped == nil)
        #expect(defaults.dictionary(forKey: SaveFolder.key)?["bookmark"] as? Data == Data("again".utf8))

        // One that can't be made again still leads to the folder this time.
        bookmarks.resolve = { [clips] _ in (clips, true) }
        bookmarks.make = { _ in throw CocoaError(.fileReadUnknown) }
        #expect(await saveFolder().place().skipped == nil)
        #expect(defaults.dictionary(forKey: SaveFolder.key)?["bookmark"] as? Data == Data("again".utf8))
    }

    @Test func accessToAFolderIsKeptWhileAnotherIsChosen() async throws {
        let (started, stopped) = logAccess()
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let folder = saveFolder()
        try await folder.choose(clips)
        _ = await folder.place()
        #expect(started.paths == [clips.path])
        try await folder.choose(other)
        _ = await folder.place()
        #expect(started.paths == [clips.path, other.path])
        #expect(stopped.paths.isEmpty)
        // Started again for the next recording, then the earlier one ends.
        _ = await folder.place()
        #expect(started.paths.count == 3)
        #expect(stopped.paths == [other.path])
    }

    @Test func aChoiceThatFailsLeavesTheSettingAsItWas() async throws {
        try await saveFolder().choose(clips)
        bookmarks.make = { _ in throw CocoaError(.fileReadNoPermission) }
        let folder = saveFolder()
        await #expect(throws: CocoaError.self) { try await folder.choose(root) }
        #expect(folder.name.full == clips.path)
    }

    @Test func aFolderThatTakesLongToKeepDoesNotUndoAReset() async throws {
        let (asked, answers) = (Log(), DispatchSemaphore(value: 0))
        let make = bookmarks.make
        bookmarks.make = {
            asked.add($0.path)
            answers.wait()
            return try make($0)
        }
        let folder = saveFolder()
        let choosing = Task { [clips] in try await folder.choose(clips) }
        while asked.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        folder.reset()
        answers.signal()
        try await choosing.value
        #expect(!folder.isChosen)
    }

    @Test func aDamagedSettingCountsAsNone() async {
        defaults.set(["path": "/Volumes/Spare"], forKey: SaveFolder.key)
        #expect(await saveFolder().place() == .init(url: standard, skipped: nil))
        defaults.set("nonsense", forKey: SaveFolder.key)
        #expect(!saveFolder().isChosen)
    }

    @Test func aFolderThatDoesNotAnswerIsSkippedUntilItDoes() async throws {
        try await saveFolder().choose(clips)
        let asked = Log()
        let answers = DispatchSemaphore(value: 0)
        let disk = Disk()
        let resolve = bookmarks.resolve
        bookmarks.resolve = {
            asked.add("")
            answers.wait()
            return try resolve($0)
        }
        // While the disk is asleep the limit passes at once.
        let folder = saveFolder(limit: { if !disk.isAsleep { await SaveFolderTests.noLimit() } })
        #expect(await folder.place() == .init(url: standard, skipped: clips))
        // The look may not have begun yet on a busy machine.
        while asked.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // The second recording waits for the same answer and holds up no other thread.
        #expect(await folder.place() == .init(url: standard, skipped: clips))
        #expect(folder.isChosen)

        // Awake again: the look that was still going ends. An extra one would have had to
        // be answered as well by now, so it would be counted.
        disk.wake()
        for _ in 0..<10 { answers.signal() }
        #expect(await folder.place().url.path == clips.path)
        #expect(asked.paths.count == 1)
    }

    @Test func aFolderThatAnswersInTimeIsUsedHoweverBusyTheMainThreadIs() async throws {
        try await saveFolder().choose(clips)
        let mainThreadIsHeld = DispatchSemaphore(value: 0)
        let resolve = bookmarks.resolve
        bookmarks.resolve = {
            mainThreadIsHeld.wait()
            return try resolve($0)
        }
        let asked = Asked()
        // The folder answers while the main thread is held, and the limit passes before the
        // main thread has come to that answer.
        let folder = saveFolder(limit: { @MainActor in
            mainThreadIsHeld.signal()
            while asked.folder?.isLooking == true { usleep(1000) }
        })
        asked.folder = folder
        #expect(await folder.place().url.path == clips.path)
    }

    @Test func theWaitCountsFromTheStartOfTheLook() async throws {
        try await saveFolder().choose(clips)
        let (asked, limits) = (Log(), Log())
        let answers = DispatchSemaphore(value: 0)
        defer { answers.signal() }
        bookmarks.resolve = { [clips] _ in
            asked.add("")
            answers.wait()
            return (clips, false)
        }
        let folder = saveFolder(limit: { limits.add("") })
        folder.prepare()
        while limits.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await folder.place() == .init(url: standard, skipped: clips))
        #expect(limits.paths.count == 1)

        // Awake again: found by the look that Record begins, and not looked for twice.
        answers.signal()
        while folder.isLooking { try await Task.sleep(for: .milliseconds(10)) }
        let patient = saveFolder()
        answers.signal()
        patient.prepare()
        #expect(await patient.place().url.path == clips.path)
        #expect(asked.paths.count == 2)
    }

    /// As when macOS asks about the screen first, and the person takes a while.
    @Test func aFolderThatAnswersAfterTheLimitIsUsedByARecordingThatStartsLater() async throws {
        try await saveFolder().choose(clips)
        let (disk, limits, answers) = (Disk(), Log(), DispatchSemaphore(value: 0))
        let resolve = bookmarks.resolve
        bookmarks.resolve = {
            answers.wait()
            return try resolve($0)
        }
        // While the disk is asleep the limit passes at once.
        let folder = saveFolder(limit: {
            let isAsleep = disk.isAsleep
            limits.add("")
            if !isAsleep { await SaveFolderTests.noLimit() }
        })
        folder.prepare()
        while limits.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        disk.wake()
        for _ in 0..<10 { answers.signal() }
        while folder.isLooking { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await folder.place().url.path == clips.path)
    }

    @Test func anMP4LooksForTheFolderAgain() async throws {
        try await saveFolder().choose(clips)
        try FileManager.default.removeItem(at: clips)
        let folder = saveFolder()
        // As when the toolbar comes up while the disk is away.
        folder.prepare()
        #expect(await folder.place(lookingAgain: true) == .init(url: standard, skipped: clips))
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let place = await MP4Saver.Destination(folder).find()
        #expect(place.url.path == clips.path)
        #expect(place.skipped == nil)
    }

    @Test func accessEndsForAFolderThatNothingWasSavedTo() async throws {
        let (started, stopped) = logAccess()
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let folder = saveFolder()
        try await folder.choose(clips)
        folder.prepare()
        while started.paths.isEmpty || folder.isLooking { try await Task.sleep(for: .milliseconds(10)) }
        #expect(stopped.paths.isEmpty)
        try await folder.choose(other)
        // On a busy Mac what the look found may be handed over only now, and is let go then.
        while stopped.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(started.paths == [clips.path])
        #expect(stopped.paths == [clips.path])
    }

    @Test func accessEndsForAFolderFoundAfterAnotherWasChosen() async throws {
        let (started, stopped) = logAccess()
        let (asked, answers) = (Log(), DispatchSemaphore(value: 0))
        let resolve = bookmarks.resolve
        bookmarks.resolve = {
            asked.add("")
            answers.wait()
            return try resolve($0)
        }
        let folder = saveFolder()
        try await folder.choose(clips)
        folder.prepare()
        while asked.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        folder.reset()
        answers.signal()
        while stopped.paths.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(started.paths == [clips.path])
        #expect(stopped.paths == [clips.path])
        #expect(await folder.place() == .init(url: standard, skipped: nil))
    }

    @Test func aBookmarkThatLeadsToTheWholeDiskIsMissing() async throws {
        try await saveFolder().choose(clips)
        let (started, _) = logAccess()
        bookmarks.resolve = { _ in (URL(filePath: "/"), false) }
        #expect(await saveFolder().place() == .init(url: standard, skipped: clips))
        #expect(started.paths.isEmpty)
    }

    @Test func aLinkInTheFoldersPlaceIsMissing() async throws {
        try await saveFolder().choose(clips)
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: clips, to: other)
        try FileManager.default.createSymbolicLink(at: clips, withDestinationURL: other)
        let (started, stopped) = logAccess()
        bookmarks.resolve = { [clips] _ in (clips, false) }
        #expect(await saveFolder().place() == .init(url: standard, skipped: clips))
        // Access to what can't be used ends at once.
        #expect(started.paths == stopped.paths)
    }

    @Test func aFolderPickedThroughALinkIsKeptAsWhatItLeadsTo() async throws {
        let link = root.appending(path: "Link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: clips)
        let folder = saveFolder()
        try await folder.choose(link)
        let place = await folder.place()
        #expect(place.skipped == nil)
        #expect(place.url.lastPathComponent == "Clips")
    }
}
