import ClipCutCore
import Foundation
import Observation
import Synchronization
import Testing

@testable import ClipCutApp

/// Looking closer at the preview: the steps, the limits and what stays under the pointer.
@MainActor @Suite struct PreviewZoomTests {
    /// The stage of a new window, with the row under it. The frame is 903 × 508 pt there.
    let fit = PreviewFit(
        stage: CGSize(width: 1120, height: 594), savedWidth: 1920, savedHeight: 1080, scale: 2, bottomMargin: 54)
    let middle = CGPoint(x: 560, y: 270)

    func isNear(_ one: CGPoint, _ other: CGPoint, within distance: Double = 0.001) -> Bool {
        hypot(one.x - other.x, one.y - other.y) <= distance
    }

    /// A pinch with what was at `place` at its start.
    func pinch(_ zoom: inout PreviewZoom, by factor: Double, around place: CGPoint) {
        zoom.zoom(by: factor, keeping: zoom.part(at: place, in: fit), at: place, in: fit)
    }

    @Test func theControlStepsFromFitToFourTimesAndBack() {
        var zoom = PreviewZoom()
        #expect(zoom.text == "Fit")
        #expect(zoom.spoken == "fit")
        #expect(!zoom.canZoomOut)
        #expect(zoom.frame(in: fit) == fit.frame)
        var texts: [String] = []
        while zoom.canZoomIn {
            zoom.step(closer: true, in: fit)
            texts.append(zoom.text)
            #expect(abs(zoom.frame(in: fit).width - fit.frame.width * zoom.amount) <= 0.5)
        }
        #expect(texts == ["1.5×", "2×", "3×", "4×"])
        #expect(zoom.spoken == "4 times")
        zoom.step(closer: true, in: fit)
        #expect(zoom.amount == 4)
        texts = []
        while zoom.canZoomOut {
            zoom.step(closer: false, in: fit)
            texts.append(zoom.text)
        }
        #expect(texts == ["3×", "2×", "1.5×", "Fit"])
        #expect(zoom.frame(in: fit) == fit.frame)
    }

    @Test func aStepKeepsTheMiddleOfWhatIsShown() {
        var zoom = PreviewZoom()
        pinch(&zoom, by: 2, around: CGPoint(x: 300, y: 200))
        let part = zoom.part(at: middle, in: fit)
        zoom.step(closer: true, in: fit)
        #expect(zoom.amount == 3)
        #expect(isNear(zoom.part(at: middle, in: fit), part))
    }

    @Test func aStepFromAPinchedAmountGoesToTheNextOneThatReadsDifferently() {
        var zoom = PreviewZoom()
        pinch(&zoom, by: 1.98, around: middle)
        #expect(zoom.text == "2×")
        var closer = zoom
        closer.step(closer: true, in: fit)
        #expect(closer.amount == 3)
        zoom.step(closer: false, in: fit)
        #expect(zoom.amount == 1.5)
    }

    @Test func theAmountGoesToFitAndBackToTheLastOneUsed() {
        var zoom = PreviewZoom()
        zoom.toggle(around: nil, in: fit)
        #expect(zoom.amount == 2)
        zoom.step(closer: true, in: fit)
        zoom.toggle(around: nil, in: fit)
        #expect(!zoom.isZoomed)
        zoom.toggle(around: nil, in: fit)
        #expect(zoom.amount == 3)
        // A pinch back to Fit passes every amount on the way. The one it began at counts.
        zoom.remember()
        for _ in 0..<40 { pinch(&zoom, by: 0.95, around: middle) }
        #expect(!zoom.isZoomed)
        zoom.toggle(around: nil, in: fit)
        #expect(zoom.amount == 3)
    }

    @Test func aPinchKeepsWhatIsUnderThePointer() throws {
        let model = try makeModel()
        let place = CGPoint(x: 300, y: 200)
        let part = model.zoom.part(at: place, in: fit)
        for _ in 0..<30 { model.pinched(0.03, at: place) }
        #expect(model.zoom.amount > 2)
        // At first the picture was narrower than the stage and stayed in its middle.
        #expect(isNear(model.zoom.part(at: place, in: fit), part))
        for _ in 0..<30 { model.pinched(0.5, at: place) }
        #expect(model.zoom.amount == 4)
        #expect(!model.glides)
        // After a move something else is there.
        #expect(model.press(.look(x: 1, y: 0), isRepeat: false))
        let next = model.zoom.part(at: place, in: fit)
        model.pinched(-0.2, at: place)
        #expect(isNear(model.zoom.part(at: place, in: fit), next))
        for _ in 0..<30 { model.pinched(-0.5, at: place) }
        #expect(model.zoom.frame(in: fit) == fit.frame)
    }

    /// A slow pinch sends steps far smaller than the 4% below which the preview still fits.
    @Test func aSlowPinchGetsPastTheLeastZoom() {
        var zoom = PreviewZoom()
        for _ in 0..<3 { pinch(&zoom, by: 1.01, around: middle) }
        #expect(!zoom.isZoomed)
        for _ in 0..<2 { pinch(&zoom, by: 1.01, around: middle) }
        #expect(zoom.isZoomed)
        // Zoomed in, however little, it never reads as if it were not.
        #expect(zoom.text == "1.1×")
    }

    @Test func thePictureStopsWhereTheStageShowsBesideIt() {
        var zoom = PreviewZoom()
        zoom.move(by: CGSize(width: 50, height: 50), in: fit)
        #expect(zoom.frame(in: fit) == fit.frame)
        zoom.toggle(around: nil, in: fit)
        zoom.move(by: CGSize(width: 9_000, height: 9_000), in: fit)
        #expect(zoom.frame(in: fit).origin == CGPoint(x: 32, y: 32))
        // It comes back at once: nothing is owed from past the limit.
        zoom.move(by: CGSize(width: -10, height: -20), in: fit)
        #expect(zoom.frame(in: fit).origin == CGPoint(x: 22, y: 12))
        zoom.move(by: CGSize(width: -9_000, height: -9_000), in: fit)
        #expect(abs(zoom.frame(in: fit).maxX - (1120 - 32)) < 0.001)
        // Down to the row, which starts 8 pt under this.
        #expect(abs(zoom.frame(in: fit).maxY - 540) < 0.001)
    }

    /// A tall recording zoomed in a little is still narrower than the stage.
    @Test func aSideThatFitsStaysInTheMiddle() {
        let tall = PreviewFit(
            stage: CGSize(width: 1120, height: 594), savedWidth: 608, savedHeight: 1080, scale: 2, bottomMargin: 54)
        var zoom = PreviewZoom()
        zoom.step(closer: true, in: tall)
        zoom.move(by: CGSize(width: 200, height: 0), in: tall)
        #expect(abs(zoom.frame(in: tall).midX - 560) <= 0.5)
    }

    @Test func aNewWindowSizeKeepsTheAmountAndTheMiddle() {
        var zoom = PreviewZoom()
        pinch(&zoom, by: 3, around: CGPoint(x: 400, y: 300))
        let part = zoom.part(at: middle, in: fit)
        let larger = PreviewFit(
            stage: CGSize(width: 1600, height: 900), savedWidth: 1920, savedHeight: 1080, scale: 2, bottomMargin: 54)
        #expect(isNear(zoom.part(at: CGPoint(x: 800, y: 423), in: larger), part))
        #expect(zoom.amount == 3)
    }

    @Test func thePictureIsDrawnAtItsSavedSizeAndEnlarged() {
        let saved = CGSize(width: 1920, height: 1080)
        // In less room than that it is drawn for the room, and once when it is zoomed in.
        #expect(
            fit.drawnSize(atWidth: fit.frame.width)
                == CGSize(width: fit.frame.width * 2, height: fit.frame.height * 2))
        for amount in [1.04, 1.5, 4] { #expect(fit.drawnSize(atWidth: fit.frame.width * amount) == saved) }
        let roomy = PreviewFit(
            stage: CGSize(width: 1600, height: 900), savedWidth: 1920, savedHeight: 1080, scale: 2, bottomMargin: 54)
        #expect(roomy.frame.width * 2 > 1920)
        for amount in [1.0, 2] { #expect(roomy.drawnSize(atWidth: roomy.frame.width * amount) == saved) }
    }

    @Test func zFollowsTheKeyboardLayoutAndOptionIsForTheArrows() {
        #expect(PreviewZoomKey(keyCode: 6, characters: "z", option: false) == .toggle)
        #expect(PreviewZoomKey(keyCode: 16, characters: "z", option: false) == .toggle)
        #expect(PreviewZoomKey(keyCode: 6, characters: "y", option: false) == nil)
        #expect(PreviewZoomKey(keyCode: 6, characters: "я", option: false) == .toggle)
        #expect(PreviewZoomKey(keyCode: 6, characters: "z", option: true) == nil)
        #expect(PreviewZoomKey(keyCode: 124, characters: "\u{F703}", option: true) == .look(x: 1, y: 0))
        #expect(PreviewZoomKey(keyCode: 126, characters: "\u{F700}", option: true) == .look(x: 0, y: -1))
        #expect(PreviewZoomKey(keyCode: 124, characters: "\u{F703}", option: false) == nil)
        #expect(
            PreviewZoomKey(keyCode: 124, characters: "\u{F703}", option: true, shift: true)
                == .look(x: 1, y: 0, isFar: true))
        #expect(PreviewZoomKey(keyCode: 6, characters: "Z", option: false, shift: true) == nil)
    }

    func makeModel() throws -> PreviewZoomModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewZoomTests-\(UUID())")
        let package = folder.appendingPathComponent("Recording.clipcut")
        let project = Project(
            recording: Recording(video: "screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(8_000))
        try ProjectFile.save(project, package: package)
        try Data([0]).write(to: package.appendingPathComponent("screen.mov"))
        let model = PreviewZoomModel(editor: EditorModel(try EditorPackage.open(package)))
        model.fit = fit
        return model
    }

    @Test func zoomingIsNotAnEdit() throws {
        let model = try makeModel()
        let project = model.editor.project
        model.step(closer: true)
        #expect(model.zoom.isZoomed)
        #expect(model.editor.project == project)
        #expect(!model.editor.canUndo)
    }

    @Test func zZoomsInOnWhatThePointerIsOver() throws {
        let model = try makeModel()
        let place = CGPoint(x: 300, y: 200)
        model.pointer = { place }
        let part = model.zoom.part(at: place, in: fit)
        #expect(model.press(.toggle, isRepeat: false))
        #expect(model.zoom.amount == 2)
        #expect(model.glides)
        #expect(isNear(model.zoom.part(at: place, in: fit), part))
        // Held down it does not go in and out.
        #expect(model.press(.toggle, isRepeat: true))
        #expect(model.zoom.amount == 2)
        // The button and the menu leave the pointer out of it.
        model.toggle()
        model.toggle()
        #expect(isNear(model.zoom.part(at: middle, in: fit), PreviewZoom().part(at: middle, in: fit)))
    }

    @Test func optionWithAnArrowLooksThatWay() throws {
        let model = try makeModel()
        #expect(!model.press(.look(x: 1, y: 0), isRepeat: false))
        model.toggle()
        let before = model.zoom.frame(in: fit)
        #expect(model.press(.look(x: 1, y: 0), isRepeat: false))
        #expect(model.press(.look(x: 0, y: 1), isRepeat: true))
        let after = model.zoom.frame(in: fit)
        #expect(isNear(after.origin, CGPoint(x: before.minX - 80, y: before.minY - 80), within: 0.5))
    }

    /// A scroll over the middle of the picture.
    func scroll(
        _ model: PreviewZoomModel, _ x: Double, _ y: Double, command: Bool = false,
        _ phase: PreviewZoomModel.ScrollPhase = .moved
    ) -> Bool {
        model.scrolled(
            deltaX: x, deltaY: y, isPrecise: phase != .wheel, command: command, phase: phase, at: middle)
    }

    @Test func aScrollMovesAndWithCommandZooms() throws {
        let model = try makeModel()
        // At Fit a scroll is not for the preview.
        #expect(!scroll(model, 10, 10, .began))
        #expect(scroll(model, 0, 50, command: true, .began))
        #expect(scroll(model, 0, 50, command: true))
        #expect(abs(model.zoom.amount - 2) < 0.001)
        #expect(!model.glides)
        // ⌘ let go before the fingers lift does not turn it into a move, nor does its momentum.
        let place = model.zoom.frame(in: fit)
        #expect(scroll(model, 30, 0))
        #expect(scroll(model, 30, 50, .momentum))
        #expect(model.zoom.frame(in: fit) == place)
        // The next scroll moves the picture with the fingers, and glides on.
        #expect(scroll(model, 20, 0, .began))
        #expect(scroll(model, 0, -30, .momentum))
        let after = CGPoint(x: place.minX + 20, y: place.minY - 30)
        #expect(isNear(model.zoom.frame(in: fit).origin, after, within: 0.5))
    }

    @Test(arguments: [true, false]) func scrollingBackToFitKeepsTheAmountItCameFrom(byWheel: Bool) throws {
        let model = try makeModel()
        for direction in [1.0, -1] {
            #expect(scroll(model, 0, direction * (byWheel ? 1 : 10), command: true, byWheel ? .wheel : .began))
            for _ in 0..<14 {
                #expect(scroll(model, 0, direction * (byWheel ? 1 : 10), command: true, byWheel ? .wheel : .moved))
            }
        }
        #expect(!model.zoom.isZoomed)
        model.toggle()
        #expect(abs(model.zoom.amount - pow(2, 1.5)) < 0.001)
    }

    @Test func aShortDragIsAClickAndALongOneMovesThePicture() throws {
        let model = try makeModel()
        // At Fit there is nothing to move, so any press is a click.
        model.pressed(at: middle)
        model.dragged(to: CGPoint(x: 600, y: 300))
        #expect(model.released())

        model.toggle()
        let before = model.zoom.frame(in: fit)
        model.pressed(at: middle)
        model.dragged(to: CGPoint(x: 562, y: 270))
        #expect(!model.isDragging)
        #expect(model.zoom.frame(in: fit) == before)
        #expect(model.released())

        model.pressed(at: middle)
        model.dragged(to: CGPoint(x: 570, y: 280))
        #expect(model.isDragging)
        let moved = CGPoint(x: before.minX + 10, y: before.minY + 10)
        #expect(isNear(model.zoom.frame(in: fit).origin, moved, within: 0.5))
        // Past the limit and back, the place that was pressed is under the pointer again.
        model.dragged(to: CGPoint(x: 5_000, y: 280))
        model.dragged(to: middle)
        #expect(isNear(model.zoom.frame(in: fit).origin, before.origin, within: 0.5))
        #expect(!model.released())
        #expect(!model.isDragging)
    }

    @Test func nothingZoomsWithoutAPicture() throws {
        let model = try makeModel()
        model.step(closer: true)
        model.editor.movieCouldNotBeRead()
        #expect(!model.canZoom)
        #expect(!model.canZoomIn)
        #expect(!model.canZoomOut)
        #expect(!model.press(.toggle, isRepeat: false))
        #expect(model.zoom.isZoomed)
    }

    /// The menus are worked out again only when the preview leaves Fit or is back there.
    @Test func theMenusHearOnlyWhenItStartsAndStopsBeingZoomed() throws {
        let model = try makeModel()
        func isNews(_ change: () -> Void) -> Bool {
            let news = Mutex(false)
            withObservationTracking {
                _ = model.isZoomed
            } onChange: {
                news.withLock { $0 = true }
            }
            change()
            return news.withLock { $0 }
        }
        #expect(isNews { model.pinched(0.5, at: middle) })
        #expect(model.isZoomed)
        #expect(!isNews { for _ in 0..<5 { model.pinched(0.1, at: middle) } })
        #expect(isNews { model.toggle() })
        #expect(!model.isZoomed)
    }

    /// The picture can go while it is dragged, and then nobody says that the drag has ended.
    @Test func aClickAfterADragThatNeverEndedIsAClick() throws {
        let model = try makeModel()
        model.toggle()
        model.pressed(at: middle)
        model.dragged(to: CGPoint(x: middle.x + 20, y: middle.y))
        #expect(model.isDragging)
        model.pressed(at: middle)
        #expect(model.released())
    }
}
