import AppKit
import Foundation
import Testing

@testable import ClipCutApp

/// The chip's pointer input. The drop itself is checked by hand.
@MainActor @Suite struct FileDragTests {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 200, height: 36), styleMask: .borderless, backing: .buffered, defer: true
    )
    let view = FileDragView(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
    let file = URL(fileURLWithPath: "/Users/someone/Movies/ClipCut/signup-bug.mp4")

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.file = file
    }

    func event(_ type: NSEvent.EventType, x: Double, y: Double = 18, number: Int = 0) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: 1, pressure: 1))
    }

    @Test func aPressThatStaysPutIsAClick() throws {
        var clicks = 0
        var held: [Bool] = []
        view.onClick = { clicks += 1 }
        view.onHold = { held.append($0) }
        view.mouseDown(with: try event(.leftMouseDown, x: 20))
        // A shaky press is still a press.
        view.mouseDragged(with: try event(.leftMouseDragged, x: 22))
        view.mouseUp(with: try event(.leftMouseUp, x: 22))
        #expect(clicks == 1)
        #expect(held == [true, false])
    }

    @Test func aPressThatMovesFourPointsIsADragAndNotAClick() throws {
        var clicks = 0
        var held: [Bool] = []
        var dragged: [NSDraggingItem] = []
        view.onClick = { clicks += 1 }
        view.onHold = { held.append($0) }
        view.onDrag = { dragged.append($0) }
        view.mouseDown(with: try event(.leftMouseDown, x: 20))
        view.mouseDragged(with: try event(.leftMouseDragged, x: 23))
        #expect(dragged.isEmpty)
        view.mouseDragged(with: try event(.leftMouseDragged, x: 24))
        #expect(dragged.map { $0.item as? NSURL } == [file as NSURL])
        #expect(held == [true, false])
        // One drag for a press, however far it goes, and no click at its end.
        view.mouseDragged(with: try event(.leftMouseDragged, x: 60))
        view.mouseUp(with: try event(.leftMouseUp, x: 60))
        #expect(dragged.count == 1)
        #expect(clicks == 0)
        #expect(held == [true, false])
    }

    /// With another app in front, AppKit asks the view before it hands over the press.
    @Test func aDragCanStartWhileAnotherAppIsInFront() throws {
        var clicks = 0
        var drags = 0
        view.onClick = { clicks += 1 }
        view.onDrag = { _ in drags += 1 }
        for (number, distance) in [(1, 10.0), (2, 0)] {
            let press = try event(.leftMouseDown, x: 20, number: number)
            #expect(view.acceptsFirstMouse(for: press))
            #expect(view.shouldDelayWindowOrdering(for: press))
            view.mouseDown(with: press)
            view.mouseDragged(with: try event(.leftMouseDragged, x: 20 + distance, number: number))
            view.mouseUp(with: try event(.leftMouseUp, x: 20 + distance, number: number))
        }
        // The press that stayed put only brought the window forward. The next is a click.
        #expect(drags == 1)
        #expect(clicks == 0)
        view.mouseDown(with: try event(.leftMouseDown, x: 20, number: 3))
        view.mouseUp(with: try event(.leftMouseUp, x: 20, number: 3))
        #expect(clicks == 1)
    }

    @Test func lettingGoOutsideTheChipIsNotAClick() throws {
        var clicks = 0
        view.onClick = { clicks += 1 }
        view.mouseDown(with: try event(.leftMouseDown, x: 199))
        view.mouseUp(with: try event(.leftMouseUp, x: 201))
        #expect(clicks == 0)
    }

    @Test func aCopyPastesAsAFile() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("before", forType: .string)
        FileChipView.copy(file, to: pasteboard)
        let read = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        #expect(read as? [URL] == [file])
        #expect(pasteboard.string(forType: .fileURL) == file.absoluteString)
    }

    /// The icon service is not asked during a drag: the main thread would wait for it.
    @Test func aDragShowsTheIconItWasGiven() throws {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        view.icon = bitmap.cgImage
        let shown = try #require(view.draggingItem(for: file, at: .zero).imageComponents?.first)
        #expect((shown.contents as? NSImage)?.size == NSSize(width: 48, height: 48))
    }

    @Test func aFilmStandsInForAnIconThatHasNotBeenRead() async throws {
        let icon = FinderIcon()
        await icon.read(from: file)
        // The file is not there, so there is nothing to ask for.
        #expect(icon.image == nil)
        let shown = try #require(view.draggingItem(for: file, at: .zero).imageComponents?.first)
        let picture = try #require(shown.contents as? NSImage)
        #expect(picture.size == NSSize(width: 48, height: 48))
        // Filled to its edges, with the film's lighter lines in the middle.
        let bitmap = try #require(picture.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let edge = try #require(bitmap.colorAt(x: 1, y: 1))
        #expect(edge.alphaComponent == 1)
        let middle = bitmap.pixelsHigh / 2
        let across = (0..<bitmap.pixelsWide).compactMap { bitmap.colorAt(x: $0, y: middle)?.brightnessComponent }
        #expect(try #require(across.max()) > edge.brightnessComponent + 0.4)
    }

    @Test func aDragCarriesTheFileItself() throws {
        let item = view.draggingItem(for: file, at: NSPoint(x: 20, y: 18))
        #expect(item.item as? NSURL == file as NSURL)
        #expect(item.draggingFrame.contains(NSPoint(x: 20, y: 18)))
        #expect(!view.mouseDownCanMoveWindow)
    }
}
