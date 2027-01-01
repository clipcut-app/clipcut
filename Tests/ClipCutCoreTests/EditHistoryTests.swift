import Testing

@testable import ClipCutCore

@Suite struct EditHistoryTests {
    let project = Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080), duration: .seconds(20))

    func range(_ start: Double, _ end: Double) -> TimeRange {
        TimeRange(start: .seconds(start), end: .seconds(end))
    }

    @Test func undoAndRedoRestoreExactProjects() throws {
        var history = EditHistory(project: project)
        #expect(!history.canUndo && !history.canRedo)

        try history.apply(.cut(range(2, 3)))
        let afterCut = history.project
        try history.apply(.setPadding(0.1))
        #expect(history.undoCommand == .setPadding(0.1))

        #expect(history.undo() == .setPadding(0.1))
        #expect(history.project == afterCut)
        #expect(history.undo() == .cut(range(2, 3)))
        #expect(history.project == project)
        #expect(history.undo() == nil)
        #expect(history.project == project)

        #expect(history.redoCommand == .cut(range(2, 3)))
        #expect(history.redo() == .cut(range(2, 3)))
        #expect(history.project == afterCut)
        #expect(history.redo() == .setPadding(0.1))
        #expect(history.redo() == nil)
        #expect(history.project.style.padding == 0.1)
    }

    @Test func aNewEditClearsRedo() throws {
        var history = EditHistory(project: project)
        try history.apply(.setPadding(0.1))
        history.undo()
        try history.apply(.setCornerRadius(0.02))
        #expect(!history.canRedo)
        #expect(history.redo() == nil)
        #expect(history.project.style.padding == project.style.padding)
    }

    @Test func failedAndUnchangedEditsAreNotSteps() throws {
        var history = EditHistory(project: project)
        #expect(throws: EditError.unknownCut("cut-1")) { try history.apply(.removeCut(id: "cut-1")) }
        try history.apply(.setPadding(project.style.padding))
        #expect(!history.canUndo)
        #expect(history.project == project)

        try history.apply(.setPadding(0.1))
        history.undo()
        #expect(throws: EditError.self) { try history.apply(.setPadding(9)) }
        #expect(history.canRedo, "a failed edit leaves redo alone")
    }

    @Test func oneDragIsOneStep() throws {
        var history = EditHistory(project: project)
        try history.apply(.setCursorScale(2))
        try history.apply(.setPadding(0.1))
        try history.apply(.setPadding(0.2), mergingWithLast: true)
        try history.apply(.setPadding(0.25), mergingWithLast: true)
        #expect(history.undoCommand == .setPadding(0.25))

        history.undo()
        #expect(history.project.style.padding == project.style.padding)
        #expect(history.project.cursor.scale == 2)

        history.redo()
        #expect(history.project.style.padding == 0.25)
    }

    @Test func aDragBackToTheStartLeavesNoStep() throws {
        var history = EditHistory(project: project)
        try history.apply(.setPadding(0.1))
        try history.apply(.setPadding(project.style.padding), mergingWithLast: true)
        #expect(!history.canUndo)
        #expect(history.project == project)
    }

    @Test func aDragThatStartsWithNoChangeStaysItsOwnStep() throws {
        var history = EditHistory(project: project)
        try history.apply(.setCursorScale(2))
        try history.apply(.setPadding(project.style.padding))
        try history.apply(.setPadding(0.1), mergingWithLast: true)
        try history.apply(.setPadding(project.style.padding), mergingWithLast: true)
        try history.apply(.setPadding(0.2), mergingWithLast: true)

        history.undo()
        #expect(history.project.style.padding == project.style.padding)
        #expect(history.project.cursor.scale == 2)
    }

    @Test func aDragThatStartsWithAFailedChangeStaysItsOwnStep() throws {
        var history = EditHistory(project: project)
        try history.apply(.setCursorScale(2))
        #expect(throws: EditError.self) { try history.apply(.setPadding(9)) }
        try history.apply(.setPadding(0.2), mergingWithLast: true)

        history.undo()
        #expect(history.project.cursor.scale == 2)
    }

    @Test func mergingNeverReachesPastAnUndo() throws {
        var history = EditHistory(project: project)
        try history.apply(.setPadding(0.1))
        history.undo()
        try history.apply(.setPadding(0.2), mergingWithLast: true)
        history.undo()
        #expect(history.project == project)
        #expect(!history.canUndo)
    }

    /// Only the redo half can be seen: `undo()` returns nil only when there are no
    /// steps, and then an open gesture has no step and starts from the current project,
    /// so merging into it and starting a new step give the same history.
    @Test func aRedoWithNothingToDoLeavesTheGestureOpen() throws {
        var history = EditHistory(project: project)
        try history.apply(.setPadding(0.1))
        #expect(history.redo() == nil)
        try history.apply(.setPadding(0.2), mergingWithLast: true)

        #expect(history.undo() == .setPadding(0.2))
        #expect(history.project == project)
        #expect(!history.canUndo)
    }

    @Test func historyKeepsOnlyTheLatestSteps() throws {
        var history = EditHistory(project: project, limit: 3)
        for index in 1...5 {
            try history.apply(.setCursorScale(1 + Double(index) / 4))
        }
        var undone = 0
        while history.undo() != nil { undone += 1 }
        #expect(undone == 3)
        #expect(history.project.cursor.scale == 1.5)

        #expect(EditHistory(project: project, limit: 0).limit == 1)
    }

    /// Any run of edits followed by as many undos gives back the original project,
    /// and as many redos then give back the edited one.
    @Test func undoingEveryStepGivesTheOriginal() {
        var random = SplitMix64(seed: 22)
        for _ in 0..<40 {
            var history = EditHistory(project: project)
            var steps = 0
            for _ in 0..<random.next(below: 25) {
                let before = history.project
                do {
                    try history.apply(randomCommand(&random, in: history.project))
                    if history.project != before { steps += 1 }
                } catch {
                    #expect(history.project == before)
                }
            }
            let edited = history.project
            for _ in 0..<steps { #expect(history.undo() != nil) }
            #expect(history.project == project)
            #expect(!history.canUndo)
            for _ in 0..<steps { #expect(history.redo() != nil) }
            #expect(history.project == edited)
        }
    }

    private func randomCommand(_ random: inout SplitMix64, in current: Project) -> EditCommand {
        let start = Double(random.next(below: 19))
        let span = range(start, start + 1 + Double(random.next(below: 3)))
        let amount = Double(random.next(below: 5)) / 4
        switch random.next(below: 19) {
        case 0: return .trim(span)
        case 1, 2: return .cut(span)
        case 3: return .removeCut(id: current.timeline.cuts.randomID(&random) ?? "cut-1")
        case 4: return .setBackground(.solid(RGBAColor(red: UInt8(random.next(below: 256)), green: 0, blue: 0)))
        case 5: return .setPadding(amount * Style.paddingRange.upperBound)
        case 6: return .setCornerRadius(amount * Style.cornerRadiusRange.upperBound)
        case 7: return .setCursorScale(1 + amount)
        case 8: return .setCursorHidesWhenIdle(random.next(below: 2) == 0)
        case 9: return .setZoomEnabled(random.next(below: 2) == 0)
        case 10: return .addZoom(range: span, scale: 1 + amount, focus: nil)
        case 11: return .split(at: .seconds(start))
        case 12: return .removeSplit(id: current.timeline.splits.randomID(&random) ?? "split-1")
        case 13: return .setZoomRange(id: current.zoom.regions.randomID(&random) ?? "zoom-1", range: span)
        case 14: return .setZoomScale(id: current.zoom.regions.randomID(&random) ?? "zoom-1", scale: 1 + amount)
        case 15: return .setZoomFocus(id: current.zoom.regions.randomID(&random) ?? "zoom-1", focus: nil)
        case 16: return .setEveryZoomScale(1 + amount)
        case 17: return .zoomWholeRecording(id: current.zoom.regions.randomID(&random) ?? "zoom-1")
        default: return .removeZoom(id: current.zoom.regions.randomID(&random) ?? "zoom-1")
        }
    }
}

extension SplitMix64 {
    fileprivate mutating func next(below bound: Int) -> Int {
        Int(next(in: 0...UInt64(bound - 1)))
    }
}

extension Array where Element: Identifiable, Element.ID == String {
    fileprivate func randomID(_ random: inout SplitMix64) -> String? {
        isEmpty ? nil : self[random.next(below: count)].id
    }
}
