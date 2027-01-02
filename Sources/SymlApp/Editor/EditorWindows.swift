import AppKit
import SymlCapture
import os

/// Opens recordings in editor windows: one window per recording, and opening one that is
/// already open brings its window forward.
@MainActor
final class EditorWindows {
    /// Tests keep windows off screen: ordering one in waits on the window server.
    private let showsWindows: Bool
    let alerts: EditorAlerts
    /// Asks what to do with a recording that was cut short, before anything in it changes.
    /// Tests answer without an alert.
    private let askAboutCutShort: (@MainActor (CutShortRecording.State, URL) async -> CutShortAnswer)?
    private let moveToTrash: @Sendable (URL) throws(RecoveryError) -> Void
    /// Whether Syml records into the package at a URL now.
    var isRecording: @MainActor (URL) async -> Bool = { _ in false }

    /// Called with each error an editor window or an alert shows.
    var onError: @MainActor (ReportedError) -> Void = { _ in }
    /// Report… was pressed beside an error, and whether it can be now.
    var onReport: @MainActor (ReportedError) -> Void = { _ in }
    var canReport: @MainActor () -> Bool = { true }

    /// Makes a window's editor. Tests put a stand-in for the disk under it.
    private let makeModel: @MainActor (EditorPackage.Opened, _ wasCutShort: Bool) -> EditorModel

    /// `openAgain` when the recording was opened again meanwhile, which may find it changed.
    enum CutShortAnswer { case recover, moveToTrash, leave, openAgain }

    init(
        showsWindows: Bool = true,
        askAboutCutShort: (@MainActor (CutShortRecording.State, URL) async -> CutShortAnswer)? = nil,
        moveToTrash: @escaping @Sendable (URL) throws(RecoveryError) -> Void = { url throws(RecoveryError) in
            try RecordingRecovery.moveToTrash(url)
        },
        makeModel: @escaping @MainActor (EditorPackage.Opened, _ wasCutShort: Bool) -> EditorModel = {
            EditorModel($0, wasCutShort: $1)
        }
    ) {
        self.showsWindows = showsWindows
        alerts = EditorAlerts(showsWindows: showsWindows)
        self.moveToTrash = moveToTrash
        self.makeModel = makeModel
        self.askAboutCutShort = askAboutCutShort
        alerts.willShow = { [weak self] in self?.leaveFullScreenPreview() }
        alerts.onError = { [weak self] in self?.onError($0) }
        focus.undoTyping = { [weak self] redo in
            guard let self, let controller = windows.values.first(where: { $0.model === focus.model }) else { return }
            controller.undoTyping(redo: redo)
        }
    }

    /// The editor in front, if an editor window is key.
    let focus = EditorFocus()
    private var windows: [EditorPackage.Identity: EditorWindowController] = [:]
    /// Saves still running for windows that have closed. Each package keeps one chain, so
    /// a second close waits for the first and quitting waits for both.
    private var closing: [EditorPackage.Identity: (number: Int, task: Task<Void, Never>)] = [:]
    private var closes = 0
    /// Finished MP4s still being moved into place for windows that have closed.
    private var moves: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Syml is about to end, so nothing more is said.
    var isQuitting = false
    private var opening: Set<String> = []
    /// Recordings that were opened again while they were being opened, and whether that was
    /// as one that was cut short.
    private var openedAgain: [String: Bool] = [:]

    /// Opens the project package at `url`. A project that cannot be opened gets an alert
    /// and no window. `wasCutShort` when its project was made of what a recording had written
    /// before it failed: the window then says that the end is missing.
    func open(_ url: URL, wasCutShort: Bool = false) async {
        // One recording is asked about once, also when it is opened through a link.
        await open(url, path: url.resolvingSymlinksInPath().path, wasCutShort: wasCutShort)
    }

    /// `path` stands for the recording until this returns. It isn't worked out again: links are
    /// only followed while the package is there, and it can be renamed during a question.
    private func open(_ url: URL, path: String, wasCutShort: Bool) async {
        if let controller = controller(for: url) {
            bringForward(controller)
            return
        }
        guard opening.insert(path).inserted else {
            openedAgain[path] = wasCutShort || openedAgain[path] == true
            // Stop, for one, has made the project that the alert is about.
            alerts.openedAgain(path, isOver: await CutShortRecording.hasProject(url))
            return
        }
        openedAgain[path] = nil
        defer {
            opening.remove(path)
            alerts.end(path)
        }

        // A window on this package that just closed may still be saving: reading before
        // that lands would start from the old project, and its save would then be lost.
        await savesFinished(for: url)

        // Reading and migrating a project can take a moment for a large file.
        let result = await Task.detached { () -> Result<EditorPackage.Opened, EditorOpenFailure> in
            do throws(EditorOpenFailure) {
                let opened = try EditorPackage.open(url)
                // Half-written files a crash left behind. Only old ones go, so a write
                // under way elsewhere keeps its file.
                opened.package.removeLeftoverParts()
                return .success(opened)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let opened):
            let identity = opened.package.identity
            // Reached by another path while it was being read: two windows on one package
            // would overwrite each other's edits.
            if let controller = windows[identity] {
                bringForward(controller)
                return
            }
            let wasCutShort = wasCutShort || openedAgain[path] == true
            // A window reached by another path closed while this one was reading.
            if closing[identity] != nil {
                opening.remove(path)
                await open(url, path: path, wasCutShort: wasCutShort)
                return
            }
            let model = makeModel(opened, wasCutShort)
            model.onError = { [weak self] in self?.onError($0) }
            let controller = EditorWindowController(model: model)
            controller.onReport = { [weak self] in self?.onReport($0) }
            controller.canReport = { [weak self] in self?.canReport() ?? false }
            controller.onClose = { [weak self] in self?.closed(identity, model) }
            controller.onKeyChange = { [weak self, weak controller] isKey in
                guard let self, let controller else { return }
                if isKey {
                    focus.set(controller, isFullScreen: false)
                } else if focus.model === controller.model {
                    focus.clear()
                }
            }
            controller.fullScreen.showsWindow = showsWindows
            controller.fullScreen.onKeyChange = { [weak self, weak controller] isKey in
                guard let self, let controller else { return }
                if isKey {
                    focus.set(controller, isFullScreen: true)
                } else if focus.model == nil, focus.fullScreen === controller.fullScreen {
                    focus.clear()
                }
            }
            windows[identity] = controller
            bringForward(controller)
        case .failure(let failure):
            await openWithoutProject(url, path: path, failure)
        }
    }

    /// Opens the package at `url` again, which was opened again while it was being opened.
    private func startOver(_ url: URL, path: String, wasCutShort: Bool = false) async {
        let asCutShort = openedAgain.removeValue(forKey: path)
        opening.remove(path)
        await open(url, path: path, wasCutShort: wasCutShort || asCutShort == true)
    }

    /// The project of the package at `url` can't be opened. Says why, or asks about a recording
    /// that was cut short.
    private func openWithoutProject(_ url: URL, path: String, _ failure: EditorOpenFailure) async {
        let stamp = CutShortRecording.stamp(of: url)
        guard failure == .unreadable, let state = await CutShortRecording.state(of: url) else {
            return await say(EditorAlert(failure), about: url, path: path)
        }
        let answer = await ask(state, about: url, path: path)
        if answer == .openAgain { return await startOver(url, path: path) }
        // It may have been a recording under way, which ended and was opened meanwhile.
        let asCutShort = openedAgain.removeValue(forKey: path)
        // Whatever was answered, only a movie that was left alone is recovered, if it plays, or
        // moved.
        let failed: RecoveryError?
        switch (answer, state) {
        case (.recover, .recoverable), (.moveToTrash, .recoverable), (.moveToTrash, .empty):
            guard CutShortRecording.stamp(of: url) == stamp else {
                return await say(.mayBeRecording, about: url, path: path)
            }
            if answer == .moveToTrash {
                failed = await trash(url)
                if failed == nil { return }
            } else {
                failed = await Self.recover(url)
            }
        default:
            guard let asCutShort, await CutShortRecording.state(of: url) == nil else { return }
            return await startOver(url, path: path, wasCutShort: asCutShort)
        }
        switch failed {
        case nil, .hasProject:
            await startOver(url, path: path, wasCutShort: failed == nil || asCutShort == true)
        case .beingWritten: await say(.beingWritten, about: url, path: path)
        case .writeFailed: await say(.notWritten, about: url, path: path)
        case .trashFailed: await say(.notTrashed, about: url, path: path)
        case .notARecording, .noMovie, .unreadableMovie: await say(EditorAlert(.unreadable), about: url, path: path)
        }
    }

    private func say(_ state: CutShortRecording.State, about url: URL, path: String) async {
        if await ask(state, about: url, path: path) == .openAgain { await startOver(url, path: path) }
    }

    private func say(_ alert: EditorAlert, about url: URL, path: String) async {
        if await show(alert, about: url, path: path) == nil { await startOver(url, path: path) }
    }

    private func ask(_ state: CutShortRecording.State, about url: URL, path: String) async -> CutShortAnswer {
        let isRecording = state == .beingWritten ? await isRecording(url) : false
        // Stop, for one, has made its project meanwhile. The last thing to wait for before asking.
        if openedAgain[path] != nil, await CutShortRecording.hasProject(url) { return .openAgain }
        if let askAboutCutShort { return await askAboutCutShort(state, url) }
        let folder = SaveFolderName(url.deletingLastPathComponent()).full
        return switch await show(EditorAlert(state, folder: folder, isRecording: isRecording), about: url, path: path) {
        case .open: .recover
        case .moveToTrash: .moveToTrash
        case .ok, .cancel, .showInFinder: .leave
        case nil: .openAgain
        }
    }

    /// Returns the button pressed, or `nil` if the recording was opened again instead.
    private func show(_ alert: EditorAlert, about url: URL, path: String) async -> EditorAlert.Button? {
        let answer = await alerts.ask(alert, about: path)
        if answer == .showInFinder { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        return answer
    }

    /// Moves a recording that was cut short to the Trash. Returns why it could not.
    private func trash(_ url: URL) async -> RecoveryError? {
        let failed = await Task.detached { [moveToTrash] () -> RecoveryError? in
            do throws(RecoveryError) {
                try moveToTrash(url)
                return nil
            } catch {
                return error
            }
        }.value
        if let failed {
            Self.log.error("A cut short recording was not moved: \(failed.description, privacy: .private)")
        }
        return failed
    }

    /// Makes the project of a recording that was cut short. Returns why it could not.
    private static func recover(_ url: URL) async -> RecoveryError? {
        do throws(RecoveryError) {
            try await RecordingRecovery.recover(url)
            return nil
        } catch {
            log.error("A cut short recording was not recovered: \(error.description, privacy: .private)")
            return error
        }
    }

    private static let log = Logger(subsystem: "io.github.syml-app.Syml", category: "editor")

    /// Whether any recording is open, counting windows that are minimised or hidden with ⌘H.
    var hasOpenWindow: Bool { !windows.isEmpty }

    /// The window showing the recording at `url`, if one is open. Any path to the package
    /// finds it: a link, another letter case, or its new name after a rename.
    func controller(for url: URL) -> EditorWindowController? {
        EditorPackage.Identity(of: url).flatMap { windows[$0] }
    }

    /// Goes back to the editor from a full-screen preview: the recording toolbar or an alert would
    /// be under it. Returns the part of the screen that one in front of everything covered.
    @discardableResult func leaveFullScreenPreview() -> CGRect? {
        let previews = windows.values.map(\.fullScreen).filter(\.isOn)
        let covered = previews.compactMap(\.window).first(where: \.isKeyWindow)?.frame
        for preview in previews { preview.goBack(atOnce: true) }
        return covered
    }

    /// Quitting while a window saves an MP4 asks that window first. Returns whether it asked.
    /// Stop and close, or Quit, calls `quit` once the window has closed; Keep saving, or
    /// Keep waiting, leaves Syml open.
    func askToQuit(then quit: @escaping @MainActor () -> Void) -> Bool {
        guard let controller = windows.values.first(where: { $0.model.saver.isSaving }) else { return false }
        bringForward(controller)
        return controller.askToClose(then: quit)
    }

    private func bringForward(_ controller: EditorWindowController) {
        if showsWindows { controller.show() }
    }

    /// Writes every window's unsaved edits, and waits for saves started by windows that
    /// have closed, for when Syml quits. All at once: a disk that doesn't answer doesn't
    /// hold up the edits of a recording on another one.
    func saveAll() async {
        let saves = windows.values.map { controller in Task { await controller.model.close() } }
        for save in saves { await save.value }
        for entry in closing.values {
            await entry.task.value
        }
    }

    /// Waits for the finished MP4s that closed windows left on their way into place, for
    /// when Syml quits: one that isn't there yet would be lost.
    func finishMoves() async {
        for move in moves.values { await move.value }
    }

    private func savesFinished(for url: URL) async {
        guard let identity = EditorPackage.Identity(of: url) else { return }
        while let entry = closing[identity] {
            await entry.task.value
        }
    }

    /// Closing never asks a question: anything not yet written is written now.
    private func closed(_ identity: EditorPackage.Identity, _ model: EditorModel) {
        windows[identity] = nil
        if focus.model === model { focus.clear() }
        let key = ObjectIdentifier(model.saver)
        moves[key] = Task { [saver = model.saver, package = model.package] in
            let failed = await saver.finishMove()
            moves[key] = nil
            guard let failed, !isQuitting else { return }
            // In a task of its own: quitting waits for the move, not for the alert.
            Task {
                await alerts.say(
                    EditorAlert(couldNotMoveMP4To: failed), about: package.currentURL.path,
                    unless: { isQuitting })
            }
        }
        closes += 1
        let number = closes
        let previous = closing[identity]?.task
        let task = Task {
            await previous?.value
            await model.close()
            if closing[identity]?.number == number { closing[identity] = nil }
        }
        closing[identity] = (number, task)
    }
}
