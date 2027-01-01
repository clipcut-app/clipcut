import Foundation
import Testing

@testable import ClipCutApp

/// The full-screen preview: when its strip shows, where it is, and where the picture is.
@MainActor @Suite struct PreviewStripTests {
    /// Waits that end when the test says so.
    @MainActor final class Waits {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var asked: [Duration] = []

        func wait(_ duration: Duration) async {
            asked.append(duration)
            await withCheckedContinuation { waiting.append($0) }
        }

        func end() async {
            await settle()
            let ending = waiting
            waiting = []
            for wait in ending { wait.resume() }
            await settle()
        }

        private func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }
    }

    @Test func itGoesTwoSecondsAfterTheLastMove() async {
        let waits = Waits()
        let strip = PreviewStripModel(wait: waits.wait)
        var hidden = 0
        strip.onHide = { hidden += 1 }
        #expect(!strip.isShown)
        strip.stirred()
        #expect(strip.isShown)
        await waits.end()
        #expect(waits.asked == [.seconds(2)])
        #expect(!strip.isShown)
        #expect(hidden == 1)

        // A move while it waits starts the two seconds again.
        strip.stirred()
        for _ in 0..<20 { await Task.yield() }
        strip.stirred()
        await waits.end()
        #expect(hidden == 2)
        #expect(!strip.isShown)
    }

    @Test(arguments: [PreviewStripModel.Hold.pointer, .focus, .scrubbing, .voiceOver])
    func itStaysWhileItIsHeld(by hold: PreviewStripModel.Hold) async {
        let waits = Waits()
        let strip = PreviewStripModel(wait: waits.wait)
        strip.stirred()
        strip.hold(hold, true)
        await waits.end()
        #expect(strip.isShown)
        strip.stirred()
        await waits.end()
        #expect(strip.isShown)
        strip.hold(hold, false)
        #expect(strip.isShown)
        await waits.end()
        #expect(!strip.isShown)
    }

    @Test func goingBackHidesItAtOnceAndForgetsWhatHeldIt() async {
        let waits = Waits()
        let strip = PreviewStripModel(wait: waits.wait)
        strip.hold(.pointer, true)
        #expect(strip.isShown)
        strip.end()
        #expect(!strip.isShown)
        strip.stirred()
        await waits.end()
        #expect(!strip.isShown)
    }

    @Test func thePictureFillsTheDisplayBelowTheCamera() {
        // A 14-inch MacBook Pro, where the picture is clear of the camera in the middle.
        let laptop = CGSize(width: 1512, height: 982)
        let fit = PreviewFit(display: laptop, housing: 32, savedWidth: 1920, savedHeight: 1080, scale: 2)
        #expect(fit.frame == CGRect(x: 0, y: 66, width: 1512, height: 850.5))
        #expect(PreviewStripModel.bottomMargin(under: fit.frame, in: laptop) == 7)
        // One as tall as the display starts right under it.
        let tall = PreviewFit(display: laptop, housing: 32, savedWidth: 1080, savedHeight: 1080, scale: 2)
        #expect(tall.frame.minY == 32)
        #expect(tall.frame.maxY == 982)
        // No camera, and no gap under the picture: the strip is over it.
        let desk = CGSize(width: 2560, height: 1440)
        let full = PreviewFit(display: desk, housing: 0, savedWidth: 1920, savedHeight: 1080, scale: 1)
        #expect(full.frame == CGRect(origin: .zero, size: desk))
        #expect(full.drawnSize(atWidth: 900) == CGSize(width: 1920, height: 1080))
        #expect(PreviewStripModel.bottomMargin(under: full.frame, in: desk) == 24)
    }

    @Test func aZoomedPictureCanBeMovedToTheEdgesOfTheDisplay() {
        let desk = CGSize(width: 2560, height: 1440)
        let fit = PreviewFit(display: desk, housing: 0, savedWidth: 1920, savedHeight: 1080, scale: 1)
        var zoom = PreviewZoom()
        zoom.toggle(around: nil, in: fit)
        zoom.move(by: CGSize(width: 9000, height: 9000), in: fit)
        #expect(zoom.frame(in: fit).origin == .zero)
        zoom.move(by: CGSize(width: -9000, height: -9000), in: fit)
        #expect(zoom.frame(in: fit).maxX == desk.width)
        #expect(zoom.frame(in: fit).maxY == desk.height)
    }

    @Test func fIsTheKeyThatTypesIt() {
        #expect(FullScreenPreviewKey.isPressed(keyCode: 3, characters: "f"))
        // On Dvorak it is where Y is, and the key in F's place types U.
        #expect(FullScreenPreviewKey.isPressed(keyCode: 16, characters: "f"))
        #expect(!FullScreenPreviewKey.isPressed(keyCode: 3, characters: "u"))
        // Russian.
        #expect(FullScreenPreviewKey.isPressed(keyCode: 3, characters: "а"))
    }
}
