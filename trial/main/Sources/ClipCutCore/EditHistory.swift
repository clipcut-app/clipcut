/// A project together with the edits that can be undone and redone.
///
/// Each step keeps the whole project from the other side of the edit, so undo
/// gives back exactly the project as it was, not a rebuilt one. Steps share
/// storage for the parts of the project an edit did not touch.
///
/// Only edits that change the project are steps. An edit that throws, or leaves
/// the project as it was, changes nothing here.
public struct EditHistory: Sendable {
    /// Enough for an editing session. In the worst case, a project at the
    /// 10,000 zoom region limit where every step copies the whole list, 100
    /// steps hold about 64 MB. Typical steps copy far less.
    public static let defaultLimit = 100

    public private(set) var project: Project
    /// The most steps kept for undo. The oldest step is dropped first.
    public let limit: Int

    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []
    /// The edit that later edits can merge into. Cleared by undo and redo.
    private var gesture: Gesture?

    private struct Step: Sendable {
        var command: EditCommand
        /// The project to go back to: before the edit on the undo side, after it on the redo side.
        var project: Project
    }

    private struct Gesture: Sendable {
        var base: Project
        /// Whether the latest undo step belongs to this gesture.
        var hasStep: Bool
    }

    /// `limit` is raised to 1 if lower.
    public init(project: Project, limit: Int = defaultLimit) {
        self.project = project
        self.limit = max(1, limit)
    }

    public var canUndo: Bool { !undoSteps.isEmpty }
    public var canRedo: Bool { !redoSteps.isEmpty }

    /// The edit that `undo()` would take back, for naming it in a menu.
    public var undoCommand: EditCommand? { undoSteps.last?.command }
    /// The edit that `redo()` would apply again.
    public var redoCommand: EditCommand? { redoSteps.last?.command }

    /// Applies `command` as a new step and clears redo.
    ///
    /// Pass `mergingWithLast: true` for each change after the first in one
    /// gesture, such as a slider drag, so the whole gesture is one step. That
    /// step undoes to the project from before the gesture, and there is no step
    /// if the gesture ends where it started. After an undo or redo that changes
    /// the project there is no gesture to merge into, so the next edit is a new
    /// step either way. An `undo()` or `redo()` with nothing to do returns nil and
    /// leaves the gesture open.
    public mutating func apply(_ command: EditCommand, mergingWithLast: Bool = false) throws(EditError) {
        let edited: Project
        do {
            edited = try project.applying(command)
        } catch {
            // A gesture whose first change fails still starts a gesture, so its
            // later changes do not merge into the step before it.
            if !mergingWithLast { gesture = Gesture(base: project, hasStep: false) }
            throw error
        }

        if mergingWithLast, let gesture {
            if gesture.hasStep { undoSteps.removeLast() }
            self.gesture = Gesture(base: gesture.base, hasStep: edited != gesture.base)
            if edited != gesture.base { undoSteps.append(Step(command: command, project: gesture.base)) }
        } else {
            gesture = Gesture(base: project, hasStep: edited != project)
            if edited != project { undoSteps.append(Step(command: command, project: project)) }
        }
        if undoSteps.count > limit { undoSteps.removeFirst(undoSteps.count - limit) }
        if edited != project { redoSteps.removeAll() }
        project = edited
    }

    /// Takes back the latest step. Returns its command, or nil if there was nothing to undo.
    @discardableResult
    public mutating func undo() -> EditCommand? {
        guard let step = undoSteps.popLast() else { return nil }
        gesture = nil
        redoSteps.append(Step(command: step.command, project: project))
        project = step.project
        return step.command
    }

    /// Applies the latest undone step again. Returns its command, or nil if there was nothing to redo.
    @discardableResult
    public mutating func redo() -> EditCommand? {
        guard let step = redoSteps.popLast() else { return nil }
        gesture = nil
        undoSteps.append(Step(command: step.command, project: project))
        project = step.project
        return step.command
    }
}
