import AppKit
import ClipCutCapture
import os

/// Opens recordings in editor windows: one window per recording, and opening one that is
/// already open brings its window forward.
@MainActor
final class EditorWindows {
    /// Tests keep windows off screen: ordering one in waits on the window server.
    private let showsWindows: Bool
    /// Asks what to do with a recording that was cut short, before anything in it changes.
    private let askAboutCutShort: @MainActor (CutShortRecording.State, URL) async -> CutShortAnswer

    /// Makes a window's editor. Tests put a stand-in for the disk under it.
    private let makeModel: @MainActor (EditorPackage.Opened, _ wasCutShort: Bool) -> EditorModel

    enum CutShortAnswer { case recover, leave }

    /// Until there is a question to ask, a recording that was cut short gets the same alert
    /// as a project that can't be read, and is left as it is.
    init(
        showsWindows: Bool = true,
        askAboutCutShort: @escaping @MainActor (CutShortRecording.State, URL) async -> CutShortAnswer = {
            EditorWindows.alert(.unreadable, package: $1)
            return .leave
        },
        makeModel: @escaping @MainActor (EditorPackage.Opened, _ wasCutShort: Bool) -> EditorModel = {
            EditorModel($0, wasCutShort: $1)
        }
    ) {
        self.showsWindows = showsWindows
        self.makeModel = makeModel
        self.askAboutCutShort = askAboutCutShort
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
    private var opening: Set<String> = []
    /// Recordings that were opened again while they were being opened, and whether that was
    /// as one that was cut short.
    private var openedAgain: [String: Bool] = [:]

    /// Opens the project package at `url`. A project that cannot be opened gets an alert
    /// and no window. `wasCutShort` when its project was made of what a recording had written
    /// before it failed: the window then says that the end is missing.
    func open(_ url: URL, wasCutShort: Bool = false) async {
        if let controller = controller(for: url) {
            bringForward(controller)
            return
        }
        let path = url.standardizedFileURL.path
        guard opening.insert(path).inserted else {
            openedAgain[path] = wasCutShort || openedAgain[path] == true
            return
        }
        openedAgain[path] = nil
        defer { opening.remove(path) }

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
                await open(url, wasCutShort: wasCutShort)
                return
            }
            let model = makeModel(opened, wasCutShort)
            let controller = EditorWindowController(model: model)
            controller.onClose = { [weak self] in self?.closed(identity, model) }
            controller.onKeyChange = { [weak self, weak model, weak controller] isKey in
                guard let self, let model else { return }
                if isKey {
                    focus.model = model
                    focus.timeline = controller?.timeline
                    focus.inspector = controller?.inspector
                } else if focus.model === model {
                    focus.model = nil
                    focus.timeline = nil
                    focus.inspector = nil
                }
            }
            windows[identity] = controller
            bringForward(controller)
        case .failure(let failure):
            let stamp = CutShortRecording.stamp(of: url)
            guard failure == .unreadable, let state = await CutShortRecording.state(of: url) else {
                return Self.alert(failure, package: url)
            }
            let answer = await askAboutCutShort(state, url)
            // It may have been a recording under way, which ended and was opened meanwhile.
            let asCutShort = openedAgain.removeValue(forKey: path)
            // Whatever was answered, only a movie that plays and was left alone is recovered.
            guard answer == .recover, case .recoverable = state else {
                guard let asCutShort, await CutShortRecording.state(of: url) == nil else { return }
                opening.remove(path)
                return await open(url, wasCutShort: asCutShort)
            }
            guard CutShortRecording.stamp(of: url) == stamp else {
                _ = await askAboutCutShort(.mayBeRecording, url)
                return
            }
            let result = await Self.recover(url)
            switch result {
            case nil, .hasProject:
                opening.remove(path)
                await open(url, wasCutShort: result == nil || asCutShort == true)
            case .beingWritten: _ = await askAboutCutShort(.beingWritten, url)
            case .writeFailed: _ = await askAboutCutShort(.notWritten, url)
            case .notARecording, .noMovie, .unreadableMovie, .trashFailed: Self.alert(.unreadable, package: url)
            }
        }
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

    private static let log = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "editor")

    /// Whether any recording is open, counting windows that are minimised or hidden with ⌘H.
    var hasOpenWindow: Bool { !windows.isEmpty }

    /// The window showing the recording at `url`, if one is open. Any path to the package
    /// finds it: a link, another letter case, or its new name after a rename.
    func controller(for url: URL) -> EditorWindowController? {
        EditorPackage.Identity(of: url).flatMap { windows[$0] }
    }

    /// Quitting while a window saves an MP4 asks that window first: Stop saving and close?
    /// Returns whether it asked. Stop and close calls `quit` once the save has ended; Keep
    /// saving leaves ClipCut open.
    func askToQuit(then quit: @escaping @MainActor () -> Void) -> Bool {
        guard let controller = windows.values.first(where: { $0.model.saver.isSaving }) else { return false }
        bringForward(controller)
        return controller.askToClose(then: quit)
    }

    private func bringForward(_ controller: EditorWindowController) {
        if showsWindows { controller.show() }
    }

    /// Writes every window's unsaved edits, and waits for saves started by windows that
    /// have closed, for when ClipCut quits. All at once: a disk that doesn't answer doesn't
    /// hold up the edits of a recording on another one.
    func saveAll() async {
        let saves = windows.values.map { controller in Task { await controller.model.close() } }
        for save in saves { await save.value }
        for entry in closing.values {
            await entry.task.value
        }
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
        if focus.model === model {
            focus.model = nil
            focus.timeline = nil
            focus.inspector = nil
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

    /// The two alerts the editor has, shown only when there is no window to say it in.
    private static func alert(_ failure: EditorOpenFailure, package: URL) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        switch failure {
        case .newerVersion:
            alert.messageText = "This recording was made with a newer ClipCut. Update ClipCut to open it."
            alert.addButton(withTitle: "OK")
        case .unreadable:
            alert.messageText = "ClipCut can’t read this project. The recording inside it is untouched."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Show in Finder")
        }
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([package])
        }
    }
}
