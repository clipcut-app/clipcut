import AppKit

/// Opens recordings in editor windows: one window per recording, and opening one that is
/// already open brings its window forward.
@MainActor
final class EditorWindows {
    /// Tests keep windows off screen: ordering one in waits on the window server.
    private let showsWindows: Bool

    init(showsWindows: Bool = true) {
        self.showsWindows = showsWindows
    }

    private var windows: [EditorPackage.Identity: EditorWindowController] = [:]
    /// Saves still running for windows that have closed.
    private var closing: [EditorPackage.Identity: Task<Void, Never>] = [:]
    private var opening: Set<String> = []

    /// Opens the project package at `url`. A project that cannot be opened gets an alert
    /// and no window.
    func open(_ url: URL) async {
        if let controller = controller(for: url) {
            bringForward(controller)
            return
        }
        let path = url.standardizedFileURL.path
        guard opening.insert(path).inserted else { return }
        defer { opening.remove(path) }

        // Reading and migrating a project can take a moment for a large file.
        let result = await Task.detached { () -> Result<EditorPackage.Opened, EditorOpenFailure> in
            do throws(EditorOpenFailure) {
                return .success(try EditorPackage.open(url))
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
            let model = EditorModel(opened)
            let controller = EditorWindowController(model: model)
            controller.onClose = { [weak self] in self?.closed(identity, model) }
            windows[identity] = controller
            bringForward(controller)
        case .failure(let failure):
            Self.alert(failure, package: url)
        }
    }

    /// The window showing the recording at `url`, if one is open. Any path to the package
    /// finds it: a link, another letter case, or its new name after a rename.
    func controller(for url: URL) -> EditorWindowController? {
        EditorPackage.Identity(of: url).flatMap { windows[$0] }
    }

    private func bringForward(_ controller: EditorWindowController) {
        if showsWindows { controller.show() }
    }

    /// Writes every window's unsaved edits, and waits for saves started by windows that
    /// have closed, for when ClipCut quits.
    func saveAll() async {
        for controller in windows.values {
            await controller.model.close()
        }
        for task in closing.values {
            await task.value
        }
    }

    /// Closing never asks a question: anything not yet written is written now.
    private func closed(_ identity: EditorPackage.Identity, _ model: EditorModel) {
        windows[identity] = nil
        closing[identity] = Task {
            await model.close()
            closing[identity] = nil
        }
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
