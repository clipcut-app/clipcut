import AppKit
import ClipCutCapture
import ClipCutCore
import ScreenCaptureKit

/// What a recording films.
enum RecordingTarget: Equatable, Sendable {
    case display(CGDirectDisplayID)
    /// In points from the display's bottom-left corner.
    case area(CGRect, on: CGDirectDisplayID)
    /// Only while the window's number and owner both match the choice.
    case window(DisplayCaptureSource.Window)
}

/// Records a display, an area of one, or a window into a new package in the save folder.
@MainActor
final class CaptureEngine: RecordingEngine {
    /// Makes the source for what is filmed. Tests pass a synthetic source.
    typealias SourceMaker = @MainActor (RecordingTarget) throws(CaptureError) -> any CaptureSource
    /// Records a source into the package at a URL, and reports once whether it started.
    typealias Film =
        @Sendable (
            any CaptureSource, URL, RecordedPackage, _ report: @escaping @Sendable (Bool) -> Void
        ) async -> Result<Recorder.Outcome, RecordingError>

    /// Where the last recording went, or the first will go.
    private(set) var folder: URL
    /// The chosen folder, when the last recording could not go there and went to
    /// ~/Movies/ClipCut instead.
    private(set) var skippedFolder: URL?
    /// Looked at again as each recording starts. Without one, every recording goes to `folder`.
    private let saveFolder: SaveFolder?
    private let makeSource: SourceMaker
    private let now: @MainActor () -> Date
    /// An editor window can be open while recording, and must not show up in it.
    private let ownWindows: OwnWindowSharing
    private var source: (any CaptureSource)?
    private var take: Task<Result<Recorder.Outcome, RecordingError>, Never>?
    /// The folders of the package being recorded, so a discard removes that package and not
    /// whatever its path has come to mean.
    private var recorded: RecordedPackage?
    /// Set from the moment a stop or discard begins until the take has ended, so a start
    /// that reports after it does not count as a recording.
    private var ending = false
    /// What a take whose writing failed left on the disk. Nil for one that was called off.
    private var remains: Remains?
    /// Discards that have begun and not finished. One can outlast its take: when a stop is
    /// already under way, that ends the take while the discard still removes the package.
    private var discards = 0
    /// The take has started and `start` has said so.
    private var started = false
    /// The take ended by itself before `start` had said it started.
    private var endedBeforeStartReturned = false
    var onEnded: (@MainActor (CaptureEnding) -> Void)?
    /// The package being recorded, then the last one saved.
    private(set) var package: URL?
    /// Why the last recording failed, if it did.
    private(set) var lastError: RecordingError?
    /// What is being recorded.
    private var target: RecordingTarget?
    /// Whether a display is still connected, whether a window is still open, and whether
    /// Screen Recording access is still on. Asked when capture ends with an interruption,
    /// since ScreenCaptureKit names none of these. Tests replace them.
    var displayIsOnline: @MainActor (CGDirectDisplayID) -> Bool = { CGDisplayIsOnline($0) != 0 }
    var windowIsOpen: @MainActor (DisplayCaptureSource.Window) -> Bool = {
        DisplayCaptureSource.windowBounds($0) != nil
    }
    var hasScreenAccess: @MainActor () async -> Bool = {
        guard CGPreflightScreenCaptureAccess() else { return false }
        // The preflight can keep its answer from launch. Asking for content fails once access
        // is off; it shows no prompt, since ClipCut had access a moment ago. The strip waits
        // on the answer, so after a second the preflight's answer stands.
        let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
        Task.detached {
            answer.yield(
                (try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)) != nil)
        }
        Task.detached {
            try? await Task.sleep(for: .seconds(1))
            answer.yield(true)
        }
        for await first in answers { return first }
        return true
    }
    /// Removes a discarded recording. Runs off the main actor. Tests replace it.
    var removeRecording: @Sendable (RecordedPackage) -> URL? = { $0.remove() }
    /// Films a source into a package. Tests replace it with one whose writing fails.
    var record: Film = { await CaptureEngine.record($0, to: $1, recorded: $2, report: $3) }
    /// Whether a package is still in its place, and whether its folder's disk is full. Runs
    /// on a thread of its own, since the disk may be the one that failed. Tests replace it.
    var readDisk: @Sendable (_ package: URL, _ folder: URL) -> (isKept: Bool, isFull: Bool) = {
        (FileManager.default.fileExists(atPath: $0.path), CaptureEngine.isNearlyFull($1))
    }
    /// How long a disk has to answer after writing to it has failed: as long as the recorder
    /// gives it to finish the movie.
    var diskLimit: Duration = .seconds(30)
    /// How long to wait after an interruption before looking: the stream can stop before
    /// macOS has finished taking an unplugged display away.
    var interruptionSettle: Duration = .milliseconds(500)

    init(
        folder: URL = CaptureEngine.moviesFolder,
        saveFolder: SaveFolder? = nil,
        ownWindows: OwnWindowSharing = OwnWindowSharing(),
        makeSource: @escaping SourceMaker = { target throws(CaptureError) in
            // The menu's setting, read as each recording starts.
            let hidesIcons = UserDefaults.standard.bool(forKey: RecorderToolbarModel.hidesDesktopIconsKey)
            return try DisplayCaptureSource(CaptureEngine.configuration(for: target, hidesDesktopIcons: hidesIcons))
        },
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.folder = folder
        self.saveFolder = saveFolder
        self.ownWindows = ownWindows
        self.now = now
        self.makeSource = makeSource
    }

    /// What to ask ScreenCaptureKit for.
    static func configuration(
        for target: RecordingTarget, hidesDesktopIcons: Bool
    ) -> DisplayCaptureSource.Configuration {
        switch target {
        case .display(let display): .init(displayID: display, hidesDesktopIcons: hidesDesktopIcons)
        case .area(let area, let display):
            .init(displayID: display, area: area, hidesDesktopIcons: hidesDesktopIcons)
        case .window(let window): .init(window: window)
        }
    }

    /// ~/Movies/ClipCut in the person's own home folder, not the sandbox container's.
    static var moviesFolder: URL {
        URL(filePath: home, directoryHint: .isDirectory)
            .appending(path: "Movies", directoryHint: .isDirectory)
            .appending(path: "ClipCut", directoryHint: .isDirectory)
    }

    /// The person's own home folder. In the sandbox `NSHomeDirectory()` is the container.
    static var home: String {
        getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
    }

    /// A folder as a sentence writes it: ~/Movies/ClipCut rather than the full path.
    static func displayPath(_ folder: URL, home: String = CaptureEngine.home) -> String {
        let path = folder.path(percentEncoded: false)
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard !home.isEmpty, home != "/" else { return trimmed }
        if trimmed == home { return "~" }
        return trimmed.hasPrefix(home + "/") ? "~" + trimmed.dropFirst(home.count) : trimmed
    }

    /// "ClipCut 2026-12-19 at 17.21.04.clipcut", as macOS names screenshots.
    nonisolated static func packageName(at date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let time = String(format: "%02d.%02d.%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return "ClipCut \(day) at \(time).\(ProjectFile.packageExtension)"
    }

    var isRecording: Bool { take != nil }
    /// Whether the package being recorded is the one at `url`, also after it was renamed.
    func isRecording(into url: URL) async -> Bool {
        guard isRecording, let recorded else { return false }
        // Both wait for the disk.
        return await Task.detached {
            guard let package = recorded.currentURL.flatMap(EditorPackage.Identity.init(of:)) else { return false }
            return package == EditorPackage.Identity(of: url)
        }.value
    }

    func prepare() { saveFolder?.prepare() }

    func start(_ target: RecordingTarget) async -> Bool {
        guard take == nil else { return false }
        lastError = nil
        guard let source = try? makeSource(target) else { return false }
        let date = now()
        let (started, report) = AsyncStream.makeStream(of: Bool.self)
        self.source = source
        // Not known until the take has found its folder. A discard before then must not find
        // the last recording here.
        package = nil
        remains = nil
        skippedFolder = nil
        self.target = target
        // A recording of one window holds nothing else, wherever other windows move.
        if case .window = target {} else { ownWindows.stop() }
        // Empty until a package is made, in whichever folder takes it.
        let recorded = RecordedPackage()
        self.recorded = recorded
        let take = Task {
            let result = await film(source, at: date, recorded: recorded) { report.yield($0) }
            // A recording that failed before its source started never reported.
            report.yield(false)
            report.finish()
            // Part of the take, so a stop or discard pressed meanwhile waits for it.
            if case .failure(let error) = result, !Task.isCancelled {
                // In a task of its own, so a discard waits for it rather than cutting it short.
                remains = await Task { await self.readRemains(after: error) }.value
            }
            return result
        }
        // Set before the first suspension, so a discard queued after this start always finds
        // the take. Keep any `await` below this line.
        self.take = take
        Task { [weak self] in
            let result = await take.value
            await self?.takeEnded(take, result)
        }
        var didStart = false
        for await value in started {
            didStart = value
            break
        }
        // A discard or stop while starting is ending this take, or has ended it.
        guard self.take == take, !ending else { return false }
        if !didStart || endedBeforeStartReturned {
            // Ended in the moment between starting and saying so: counted as a failed start.
            if case .failure(let error) = await take.value { lastError = error }
            end(take)
            return false
        }
        self.started = true
        return true
    }

    /// Records into a new package in the save folder. One that looked fine but refuses the
    /// package, before anything is filmed, gives way to ~/Movies/ClipCut.
    private func film(
        _ source: any CaptureSource, at date: Date, recorded: RecordedPackage,
        report: @escaping @Sendable (Bool) -> Void
    ) async -> Result<Recorder.Outcome, RecordingError> {
        let standard = saveFolder?.standard ?? folder
        let place = await saveFolder?.place()
        folder = place?.url ?? standard
        skippedFolder = place?.skipped
        let result = await film(
            source, in: folder, isStandard: folder == standard, at: date, recorded: recorded, report: report)
        guard case .failure(.cannotCreatePackage) = result, folder != standard, !Task.isCancelled else { return result }
        skippedFolder = folder
        folder = standard
        package = nil
        return await film(source, in: standard, isStandard: true, at: date, recorded: recorded, report: report)
    }

    private func film(
        _ source: any CaptureSource, in folder: URL, isStandard: Bool, at date: Date,
        recorded: RecordedPackage, report: @escaping @Sendable (Bool) -> Void
    ) async -> Result<Recorder.Outcome, RecordingError> {
        // Called off while the folder was looked for.
        guard !Task.isCancelled else { return .failure(.cannotCreatePackage("the recording was called off")) }
        let package = await Self.newPackage(in: folder, isStandard: isStandard, at: date)
        // Or while a slow disk was read.
        guard !Task.isCancelled else { return .failure(.cannotCreatePackage("the recording was called off")) }
        self.package = package
        return await record(source, package, recorded, report)
    }

    /// Reads the disk, so it runs off the main actor. Only ~/Movies/ClipCut is made when it
    /// is missing: a chosen folder that has gone since it was found is not made again.
    @concurrent nonisolated private static func newPackage(in folder: URL, isStandard: Bool, at date: Date) async -> URL
    {
        if isStandard {
            // One that can't be made refuses the package too.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return unusedPackage(in: folder, at: date)
    }

    /// A take that ended without a stop or discard: its source or its writing failed, or it
    /// reached the longest a project allows. What was filmed is saved.
    private func takeEnded(
        _ ended: Task<Result<Recorder.Outcome, RecordingError>, Never>,
        _ result: Result<Recorder.Outcome, RecordingError>
    ) async {
        guard take == ended, !ending else { return }
        guard started else {
            endedBeforeStartReturned = true
            return
        }
        var reason = StopNotice.Reason.other
        if case .success(let outcome) = result {
            reason = await self.reason(for: outcome.captureError)
            // A Stop or Discard pressed while looking ends the take as usual.
            guard take == ended, !ending else { return }
        }
        end(ended)
        switch result {
        case .success(let outcome):
            let length = Duration.nanoseconds(outcome.project.timeline.sourceDuration.nanoseconds)
            onEnded?(.saved(reason, length: length))
        case .failure(let error): onEnded?(failed(error))
        }
    }

    private func failed(_ error: RecordingError) -> CaptureEnding {
        lastError = error
        let isKept = remains?.isKept ?? false
        // Recorder removes a package with no frame written, and a moved package's path
        // leads somewhere else: Show in Finder then opens the folder.
        if error == .packageMoved || !isKept { package = nil }
        return Self.ending(
            after: error, kept: isKept, diskFull: remains?.isDiskFull ?? false, recovered: remains?.recovered)
    }

    private struct Remains: Sendable {
        var isKept: Bool
        var isDiskFull = false
        /// How much of it has a project after all.
        var recovered: Duration?
    }

    /// A disk that doesn't answer counts as one that kept the package, since the movie may
    /// well be there once the disk is back.
    private func readRemains(after error: RecordingError) async -> Remains {
        guard let package else { return Remains(isKept: false) }
        let (answers, answer) = AsyncStream.makeStream(of: Remains.self)
        Task.detached { [readDisk, folder] in
            let disk: (isKept: Bool, isFull: Bool) = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: readDisk(package, folder))
                }
            }
            let recovered = await Self.recover(package, after: error)
            answer.yield(Remains(isKept: disk.isKept, isDiskFull: disk.isFull, recovered: recovered))
        }
        let waiting = Task { [diskLimit] in
            try? await Task.sleep(for: diskLimit)
            answer.yield(Remains(isKept: true))
        }
        defer { waiting.cancel() }
        for await first in answers { return first }
        return Remains(isKept: true)
    }

    /// Makes the project of a recording whose writing failed part of the way, so the editor
    /// can open what was filmed. Returns how long that is, or nil if there is no project: the
    /// disk can be too full for that as well.
    nonisolated private static func recover(_ package: URL, after error: RecordingError) async -> Duration? {
        guard case .writeFailed(_, movieKept: true) = error,
            let project = try? await RecordingRecovery.recover(package)
        else { return nil }
        return .nanoseconds(project.timeline.sourceDuration.nanoseconds)
    }

    /// Why capture stopped. After an interruption, looks at the display and access first.
    private func reason(for error: CaptureError?) async -> StopNotice.Reason {
        // The source watches a recorded window and says when it has closed.
        if case .window? = target, case .sourceUnavailable? = error { return .windowClosed }
        guard case .interrupted? = error else { return Self.reason(for: error) }
        try? await Task.sleep(for: interruptionSettle)
        let accessAllowed = await hasScreenAccess()
        switch target {
        case .display(let display), .area(_, let display):
            return Self.reason(for: error, displayOnline: displayIsOnline(display), accessAllowed: accessAllowed)
        case .window(let window):
            let reason = Self.reason(for: error, accessAllowed: accessAllowed)
            return reason == .other && !windowIsOpen(window) ? .windowClosed : reason
        case nil:
            return Self.reason(for: error, accessAllowed: accessAllowed)
        }
    }

    /// Why capture stopped, from the error it ended with; none when it ran to the longest a
    /// project allows.
    ///
    /// An interruption is named from what the engine finds afterwards: access turned off
    /// first, since the display may still be there, then a display that is gone.
    static func reason(
        for error: CaptureError?, displayOnline: Bool = true, accessAllowed: Bool = true
    ) -> StopNotice.Reason {
        switch error {
        case .interrupted where !accessAllowed: .accessTurnedOff
        case .interrupted where !displayOnline: .displayGone
        case .permissionDenied: .accessTurnedOff
        case .sourceUnavailable: .displayGone
        case .alreadyRunning, .invalidConfiguration, .resourceAllocation, .interrupted, .fellBehind: .other
        case .ownWindowsNotHidden, nil: .other
        }
    }

    /// How a take that failed by itself ended. `Recorder` keeps nothing when no frame was
    /// written (`kept` is false); a write that failed later keeps the movie, and `recovered`
    /// is how much of it a project has been made for.
    static func ending(
        after error: RecordingError, kept: Bool, diskFull: Bool, recovered: Duration? = nil
    ) -> CaptureEnding {
        switch error {
        case .noFrames, .capture, .destinationExists, .cannotCreatePackage: .nothingFilmed
        case .writeFailed where !kept: .nothingFilmed
        case .writeFailed:
            recovered.map { .saved(diskFull ? .diskFull : .writeFailed, length: $0) }
                ?? .unsaved(diskFull ? .diskFull : .writeFailed)
        // The take's path leads elsewhere now, so whether frames were kept cannot be told
        // from it; Show in Finder then opens the folder.
        case .packageMoved: .unsaved(.writeFailed)
        }
    }

    /// Bytes free where recordings go, and bytes the recording has written so far. Nil when
    /// nothing is recording or the volume does not say. Reads the disk, so it runs off the
    /// main actor.
    func diskSpace() async -> (free: Int64, written: Int64)? {
        guard started, let package else { return nil }
        let folder = folder
        return await Task.detached { Self.diskSpace(folder: folder, package: package) }.value
    }

    nonisolated static func diskSpace(folder: URL, package: URL) -> (free: Int64, written: Int64)? {
        guard let free = FreeSpace.bytes(at: folder) else { return nil }
        var written: Int64 = 0
        let sizeKeys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        let files = FileManager.default.enumerator(at: package, includingPropertiesForKeys: sizeKeys)
        while let file = files?.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys: Set(sizeKeys)), values.isRegularFile == true else {
                continue
            }
            written += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return (free, written)
    }

    /// Whether the folder's volume has too little room left to write to.
    nonisolated static func isNearlyFull(_ folder: URL) -> Bool {
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return free.map { $0 < 100_000_000 } ?? false
    }

    /// The package for a recording started at `date`, numbered " 2", " 3" and on, as Finder
    /// does, when one started in the same second is already there.
    nonisolated static func unusedPackage(in folder: URL, at date: Date, calendar: Calendar = .current) -> URL {
        let name = packageName(at: date, calendar: calendar)
        let stem = String(name.dropLast(ProjectFile.packageExtension.count + 1))
        var url = folder.appending(path: name, directoryHint: .isDirectory)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path), number < 100 {
            url = folder.appending(
                path: "\(stem) \(number).\(ProjectFile.packageExtension)", directoryHint: .isDirectory)
            number += 1
        }
        return url
    }

    /// Stops and saves. Nil when there is nothing to stop: nothing is recording, or a stop
    /// or discard is already under way, which ends the take its own way.
    func stop() async -> CaptureEnding? {
        guard let take, let source, !ending else { return nil }
        ending = true
        defer { endingDone() }
        // Quitting while it is still starting: a source ignores a stop before it has started.
        if !started { take.cancel() }
        await source.stop()
        let result = await take.value
        end(take)
        switch result {
        case .success(let outcome):
            return .saved(.other, length: .nanoseconds(outcome.project.timeline.sourceDuration.nanoseconds))
        case .failure(let error): return failed(error)
        }
    }

    /// Ends the recording and removes its package, also while it is still starting. Returns
    /// where the package is when it could not be removed, or was moved in the meantime.
    @discardableResult func discard() async -> URL? {
        // Held here, because a stop under way for the same take can finish first and clear them.
        guard let take, let source, let recorded else { return nil }
        ending = true
        discards += 1
        defer {
            discards -= 1
            endingDone()
        }
        recorded.willBeRemoved()
        // Cancelling ends a recording whose source has not started yet, which a stop alone
        // would miss.
        take.cancel()
        await source.stop()
        _ = await take.value
        // Read only now: the take may have found its folder and named its package after this
        // began. One of a recording started since is not this one's.
        let package = self.take == nil || self.take == take ? self.package : nil
        // Off the main actor, because removing a long movie can take a moment.
        let left = await Task.detached { [removeRecording] in removeRecording(recorded) }.value
        end(take)
        if self.package == package { self.package = nil }
        return left
    }

    /// Waits until no recording is left running, for quitting: stops one that is running, or
    /// waits for the stop or discard already under way, including its save or delete.
    func finish() async {
        // Nothing to stop if a stop or discard is under way. A discard can also begin during
        // this one, and end after it.
        _ = await stop()
        guard ending || discards > 0 else { return }
        await withCheckedContinuation { waitingForEnd.append($0) }
    }

    private var waitingForEnd: [CheckedContinuation<Void, Never>] = []

    /// A stop or discard has done all it does.
    private func endingDone() {
        guard discards == 0 else { return }
        let waiting = waitingForEnd
        waitingForEnd = []
        for continuation in waiting { continuation.resume() }
    }

    private func end(_ ended: Task<Result<Recorder.Outcome, RecordingError>, Never>) {
        guard take == ended else { return }
        ownWindows.resume()
        take = nil
        recorded = nil
        source = nil
        ending = false
        started = false
        endedBeforeStartReturned = false
    }

    /// Records `source`, reporting once whether it started.
    nonisolated static func record<Source: CaptureSource>(
        _ source: Source, to package: URL, recorded: RecordedPackage, report: @escaping @Sendable (Bool) -> Void
    ) async -> Result<Recorder.Outcome, RecordingError> {
        do throws(RecordingError) {
            return .success(
                try await Recorder.record(StartReporting(source, report: report), to: package, recorded: recorded))
        } catch {
            return .failure(error)
        }
    }
}

/// Passes a source through and reports whether it started, so the strip knows when
/// filming began.
private struct StartReporting<Inner: CaptureSource>: CaptureSource {
    let inner: Inner
    let report: @Sendable (Bool) -> Void

    init(_ inner: Inner, report: @escaping @Sendable (Bool) -> Void) {
        self.inner = inner
        self.report = report
    }

    func start() async throws(CaptureError) -> Inner.Samples {
        do throws(CaptureError) {
            let samples = try await inner.start()
            report(true)
            return samples
        } catch {
            report(false)
            throw error
        }
    }

    func stop() async { await inner.stop() }
}
