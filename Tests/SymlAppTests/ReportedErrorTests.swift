import AppKit
import Foundation
import SwiftUI
import SymlCore
import SymlDesign
import SymlExport
import Testing

@testable import SymlApp

/// The last error in a report: one sentence of a fixed list, whatever was on screen.
@MainActor @Suite struct ReportedErrorTests {
    /// A disk, a folder, a recording and a display that are called after someone.
    static let person = "Mary Jones"
    static let folder = URL(filePath: "/Volumes/\(person)/\(person)'s clips", directoryHint: .isDirectory)
    static let package = folder.appending(path: "\(person) signs up.syml", directoryHint: .isDirectory)
    static let folderName = SaveFolderName(folder)

    final class Heard {
        var errors: [ReportedError] = []
    }

    let heard = Heard()

    func recorder() throws -> RecorderToolbarModel {
        let model = RecorderToolbarModel(
            defaults: try #require(UserDefaults(suiteName: "ReportedErrorTests-\(UUID().uuidString)")))
        model.onError = { [heard] in heard.errors.append($0) }
        return model
    }

    static let statuses: [(EditorStatus, ReportedError?)] = [
        (.editsNotKept(folder: folderName), .editsNotKept),
        (.saving(file: "\(person).mp4", folder: folderName), nil),
        (.waiting(folder: folderName), nil),
        (.saved(length: "0:31", width: 1920, height: 1080, size: "9.8 MB"), nil),
        (.savedElsewhere(skipped: folderName, folder: "~/Movies/Syml"), .folderMissing),
        (
            .notSavedElsewhere(skipped: folderName, folder: folderName, .noSpace(needed: "9 MB", free: "1 MB")),
            .noSpace
        ),
        (.notSavedElsewhere(skipped: folderName, folder: folderName, .diskFull(needed: "9 MB")), .saveDiskFull),
        (.notSavedElsewhere(skipped: folderName, folder: folderName, .cantWrite), .cantWriteElsewhere),
        (.stopped, nil),
        (.noSpace(needed: "9 MB", free: "1 MB"), .noSpace),
        (.diskFull(needed: "9 MB"), .saveDiskFull),
        (.cantWrite(folder: folderName), .cantWrite),
        (.encoderFailed, .encoderFailed),
        (.recordingUnreadable, .recordingUnreadable),
        (.stalled, .stalled),
        (.tooLittleLeft, nil),
        (.cantRename, .cantRename),
        (.keptMP4Name(file: "\(person).mp4"), .keptMP4Name),
        (.cutShort(length: "0:03", spoken: "3 seconds"), .cutShort),
    ]

    static let messages: [(StatusMessage, ReportedError?)] = [
        (.startFailed, .startFailed),
        (.discardFailed(package, moved: false), .notDeleted),
        (.discardFailed(package, moved: true), .movedBeforeDeleting),
        (.saveFailed(package, diskFull: false), .notFinished),
        (.saveFailed(package, diskFull: true), .notFinishedDiskFull),
        (.displayGone(switchedTo: "\(person)'s iPad"), nil),
        (.permissionNeeded, nil),
    ]

    static let stops: [(StopNotice.Reason, ReportedError?)] = [
        (.accessTurnedOff, .stoppedAccessOff), (.displayGone, .stoppedDisplayGone), (.windowClosed, nil),
        (.diskFull, .stoppedDiskFull), (.writeFailed, .stoppedWriting), (.other, .stopped),
    ]

    // MARK: No names

    /// Each error that can name a folder, a file or a display names `person` here.
    @Test func noNameGetsIntoAReport() throws {
        let alerts = [
            EditorAlert(couldNotMoveMP4To: Self.folderName),
            EditorAlert(.notWritten, folder: Self.folderName.full, isRecording: false),
        ]
        let shown =
            Self.statuses.map { ($0.0.text, ReportedError($0.0)) }
            + Self.messages.map { ($0.0.sentence, ReportedError($0.0)) }
            + Self.stops.map { reason, _ in
                let notice = StopNotice(reason: reason, savedUpTo: .seconds(58), folder: Self.folderName)
                return (notice.sentence, ReportedError(reason))
            } + alerts.map { ($0.text, $0.error) }
        #expect(shown.filter { $0.0.contains(Self.person) && $0.1 != nil }.count == 12)
        for (sentence, error) in shown {
            var details = ReportTests.details
            details.lastError = error
            let link = [details.form, details.email].map { $0?.absoluteString.removingPercentEncoding ?? "" }
            for part in details.rows.flatMap({ $0.lines + [$0.spoken] }) + [details.text] + link {
                #expect(!part.isEmpty)
                for name in ["Mary", "Jones", "clips", "signs", "/Volumes"] {
                    #expect(!part.contains(name), "\(sentence): \(part)")
                }
            }
        }
    }

    /// The words on screen, so that a person knows which error it is.
    @Test func whatAReportSaysIsWhatWasOnScreen() {
        let save = SaveFolderName(full: "the save folder")
        #expect(StatusMessage.startFailed.sentence.hasPrefix(ReportedError.startFailed.sentence))
        for (status, error) in [
            (EditorStatus.editsNotKept(folder: save), ReportedError.editsNotKept),
            (.cantWrite(folder: save), .cantWrite), (.encoderFailed, .encoderFailed),
            (.recordingUnreadable, .recordingUnreadable), (.stalled, .stalled),
            (.noSpace(needed: "", free: ""), .noSpace), (.diskFull(needed: ""), .saveDiskFull),
            (.cutShort(length: "", spoken: ""), .cutShort),
        ] {
            #expect(status.text.hasPrefix(error.sentence.dropLast()), "\(status.text)")
        }
        #expect(Set(ReportedError.allCases.map(\.sentence)).count == ReportedError.allCases.count)
        #expect(ReportedError.allCases.allSatisfy { $0.sentence.hasSuffix(".") && !$0.sentence.contains("\n") })
    }

    // MARK: Where errors come from

    @Test func theToolbarAndTheStripTellOfTheirErrors() throws {
        for (message, error) in Self.messages {
            heard.errors = []
            let model = try recorder()
            model.status.set(message)
            #expect(heard.errors == [error].compactMap(\.self), "\(message)")
            // Another message, or the end of this one, is no second error.
            model.status.set(.permissionNeeded)
            model.status.clear { $0 == message }
            #expect(heard.errors == [error].compactMap(\.self), "\(message)")
        }
        for (reason, error) in Self.stops {
            heard.errors = []
            let model = try recorder()
            model.stopNotice = StopNotice(reason: reason, savedUpTo: .seconds(58), folder: Self.folderName)
            model.stopNotice = nil
            #expect(heard.errors == [error].compactMap(\.self), "\(reason)")
        }
        heard.errors = []
        let model = try recorder()
        model.folderNotice = FolderNotice(text: Self.person, sentence: Self.person, skipped: nil)
        model.folderNotice = nil
        #expect(heard.errors == [.folderMissing])
    }

    @Test func aStatusLineIsAnErrorOrNot() {
        for (status, error) in Self.statuses { #expect(ReportedError(status) == error, "\(status)") }
    }

    @Test func aSaveTellsHowItFailed() async {
        let tests = MP4SaverTests()
        for (ending, error) in [
            (ExportError.encodeFailed("\(Self.person): -12903"), ReportedError.encoderFailed),
            (.unreadableRecording(Self.package.path), .recordingUnreadable), (.stalled, .stalled),
        ] {
            heard.errors = []
            let fake = MP4SaverTests.FakeExport()
            let saver = MP4Saver(exporting: fake.make(), calendar: MP4SaverTests.utc)
            saver.onError = { [heard] in heard.errors.append($0) }
            saver.save(tests.project, named: Self.person, to: Self.folder, folderName: Self.folderName)
            await tests.settle()
            #expect(heard.errors.isEmpty)
            fake.end(.failure(ending))
            await tests.settle()
            #expect(heard.errors == [error])
            // Report… stays under the press that may have applied a value being typed.
            #expect(saver.status?.offersReport == true)
            let status = saver.status
            saver.clearStatus()
            #expect(saver.status == status)
        }
    }

    @Test func alertsTellOfTheirErrorAsTheyAreShown() async throws {
        let alerts = EditorAlerts(showsWindows: false)
        alerts.onError = { [heard] in heard.errors.append($0) }
        for (state, error) in [
            (CutShortRecording.State.recoverable(length: .milliseconds(3_000)), ReportedError?.some(.neverFinished)),
            (.empty, .nothingSaved), (.notWritten, .projectNotWritten), (.notTrashed, .notTrashed),
            (.mayBeRecording, nil), (.beingWritten, nil),
        ] {
            heard.errors = []
            let alert = EditorAlert(state, folder: Self.folderName.full, isRecording: false)
            let asking = Task { await alerts.ask(alert, about: Self.package.path) }
            for _ in 0..<1_000 where alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(heard.errors == [error].compactMap(\.self), "\(state)")
            try #require(alerts.alert?.buttons.last).performClick(nil)
            _ = await asking.value
            alerts.end(Self.package.path)
        }
        #expect(EditorAlert(EditorOpenFailure.newerVersion).error == .newerVersion)
        #expect(EditorAlert(EditorOpenFailure.unreadable).error == .projectUnreadable)
    }

    /// The app keeps the last one, from a toolbar or an editor window, and a report has it.
    @Test func aReportHasTheLastErrorShown() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "ReportedErrorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Its movie is not there.
        let package = folder.appending(path: "Recording.syml", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ProjectFile.save(
            Project(
                recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
                duration: .milliseconds(2_000)), package: package)
        let app = AppDelegate(
            engine: CaptureEngine(folder: folder), editors: EditorWindows(showsWindows: false),
            defaults: try #require(UserDefaults(suiteName: "ReportedErrorTests-\(UUID().uuidString)")))
        #expect(app.lastError == nil)
        // The window stays open from here on, and what it shows is what its buttons hand over.
        let window = app.report.makeWindow()
        defer { window.close() }
        #expect(app.report.model.details.rows.last?.lines == ["None"])

        app.toolbarModel.status.set(.startFailed)
        #expect(app.report.model.details.rows.last?.lines == ["Could not start filming."])
        #expect(try ReportTests.items(of: app.report.model.details.form)["last-error"] == "Could not start filming.")

        await app.editors.open(package)
        let controller = try #require(app.editors.controller(for: package))
        defer { controller.window.close() }
        #expect(app.lastError == .movieMissing)
        controller.model.previewFailed()
        #expect(app.lastError == .cantPlay)
        #expect(app.report.model.details.lastError == .cantPlay)

        // Another window's error came after the one that the button is beside. Nothing opens while a
        // recording starts, which keeps the window off the screen here.
        app.toolbarModel.phase = .starting
        controller.onReport(.encoderFailed)
        #expect(app.lastError == .encoderFailed)
        app.toolbarModel.phase = .idle

        #expect(controller.canReport())
        app.toolbarModel.phase = .countdown(3)
        #expect(!controller.canReport())
    }

    // MARK: Report…

    @Test func onlyWhatThePersonCantPutRightOffersAReport() {
        let offered = Self.statuses.map(\.0).filter(\.offersReport)
        #expect(offered == [.encoderFailed, .recordingUnreadable, .stalled])
        #expect(offered.allSatisfy { !$0.showsInFinder })
        for (message, _) in Self.messages {
            #expect((message.buttonTitle == "Report…") == (message == .startFailed), "\(message)")
        }
    }

    /// Each fits on one line with its button. Keeps pictures where CI keeps the frames that
    /// differ from their golden ones.
    @Test func theButtonIsBesideTheSentence() throws {
        let lines = [
            ("encoder", EditorStatus.encoderFailed), ("unreadable", .recordingUnreadable), ("stalled", .stalled),
        ]
        for (name, status) in lines {
            let line = StatusLine(status: status, besideZoom: false, retry: {}, showInFinder: {})
            #expect(try keep(line, as: "line-\(name)") == 30 + 2 * Spacing.s4)
        }
        let slip = StatusSlipView(model: try recorder(), message: .startFailed, onButton: {})
        #expect(try keep(slip, as: "slip") == StatusSlipPanel.height + 2 * Spacing.s4)
    }

    /// Returns how tall it is, with a margin.
    func keep(_ view: some View, as name: String) throws -> CGFloat {
        let host = NSHostingView(
            rootView: view.padding(Spacing.s4).frame(width: 760).background(Color(Palette.bench100)))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        try ReportTests().keep(window, as: "report-\(name)")
        return host.fittingSize.height
    }
}
