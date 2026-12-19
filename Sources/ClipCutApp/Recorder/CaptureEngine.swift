import AppKit
import ClipCutCapture
import ClipCutCore

/// Records the display the toolbar is on into a new package in ~/Movies/ClipCut.
@MainActor
final class CaptureEngine: RecordingEngine {
    /// Makes the source for a display. Tests pass a synthetic source.
    typealias SourceMaker = @MainActor (CGDirectDisplayID) throws(CaptureError) -> any CaptureSource

    /// Where recordings go. Fixed until the save folder setting lands.
    let folder: URL
    private let makeSource: SourceMaker
    private var source: (any CaptureSource)?
    private var take: Task<Result<Recorder.Outcome, RecordingError>, Never>?
    /// Set from the moment a stop or discard begins until the take has ended, so a start
    /// that reports after it does not count as a recording.
    private var ending = false
    /// The package being recorded, then the last one saved.
    private(set) var package: URL?
    /// Why the last recording failed, if it did.
    private(set) var lastError: RecordingError?

    init(
        folder: URL = CaptureEngine.moviesFolder,
        makeSource: @escaping SourceMaker = { display throws(CaptureError) in
            try DisplayCaptureSource(.init(displayID: display))
        }
    ) {
        self.folder = folder
        self.makeSource = makeSource
    }

    /// ~/Movies/ClipCut in the person's own home folder, not the sandbox container's.
    static var moviesFolder: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(filePath: home, directoryHint: .isDirectory)
            .appending(path: "Movies", directoryHint: .isDirectory)
            .appending(path: "ClipCut", directoryHint: .isDirectory)
    }

    /// "ClipCut 2026-12-19 at 17.21.04.clipcut", as macOS names screenshots.
    static func packageName(at date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let time = String(format: "%02d.%02d.%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return "ClipCut \(day) at \(time).\(ProjectFile.packageExtension)"
    }

    var isRecording: Bool { take != nil }

    /// Window and Area record once their sources land.
    static let recordableModes: Set<RecordingMode> = [.display]

    func start(mode: RecordingMode, display: CGDirectDisplayID, area: CGRect?) async -> Bool {
        // The toolbar keeps Record off for the other modes.
        guard Self.recordableModes.contains(mode), take == nil else { return false }
        lastError = nil
        let source: any CaptureSource
        do {
            source = try makeSource(display)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return false
        }
        let package = folder.appending(path: Self.packageName(at: .now), directoryHint: .isDirectory)
        let (started, report) = AsyncStream.makeStream(of: Bool.self)
        self.source = source
        self.package = package
        let take = Task.detached {
            let result = await Self.record(source, to: package) { report.yield($0) }
            // A recording that failed before its source started never reported.
            report.yield(false)
            report.finish()
            return result
        }
        self.take = take
        var didStart = false
        for await value in started {
            didStart = value
            break
        }
        // A discard or stop while starting is ending this take, or has ended it.
        guard self.take == take, !ending else { return false }
        if !didStart {
            if case .failure(let error) = await take.value { lastError = error }
            end(take)
        }
        return didStart
    }

    func stop() async -> Bool {
        guard let take, let source, !ending else { return false }
        ending = true
        await source.stop()
        let result = await take.value
        end(take)
        switch result {
        case .success:
            return true
        case .failure(let error):
            lastError = error
            return false
        }
    }

    /// Ends the recording and removes its package, also while it is still starting.
    func discard() async {
        guard let take, let source else { return }
        ending = true
        // Cancelling ends a recording whose source has not started yet, which a stop alone
        // would miss.
        take.cancel()
        await source.stop()
        _ = await take.value
        end(take)
        if let package { try? FileManager.default.removeItem(at: package) }
        package = nil
    }

    private func end(_ ended: Task<Result<Recorder.Outcome, RecordingError>, Never>) {
        guard take == ended else { return }
        take = nil
        source = nil
        ending = false
    }

    /// Records `source`, reporting once whether it started.
    nonisolated private static func record<Source: CaptureSource>(
        _ source: Source, to package: URL, report: @escaping @Sendable (Bool) -> Void
    ) async -> Result<Recorder.Outcome, RecordingError> {
        do throws(RecordingError) {
            return .success(try await Recorder.record(StartReporting(source, report: report), to: package))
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
