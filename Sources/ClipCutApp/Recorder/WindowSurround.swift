import AppKit

/// Where the window being recorded is, and which windows are in front of it. In global points
/// from the top-left of the main display, as the window server gives them.
struct WindowPlace: Equatable, Sendable {
    var bounds: CGRect
    var covers: [CGRect]

    /// Finds the window `id` among `windows`, front to back, or nothing once it has closed or
    /// its number belongs to another process's window.
    ///
    /// The recorded app's own windows don't count as in front of it: a recording of one window
    /// also holds its sheets and pop-overs, and nothing tells those from a second window or a
    /// palette, which it doesn't hold. What is recorded must never look as if it isn't.
    ///
    /// Nor do ClipCut's own above the layer of ordinary windows, such as the strip and the dark
    /// itself, and those from the Dock's layer up. Menus are there, which stay
    /// above the dark, and some apps keep a clear window the size of the display there. The Dock
    /// has one of its own a little lower while Mission Control opens and closes. A floating window
    /// over all of a display is taken for a clear one too: nothing tells whether it is.
    init?(
        of id: UInt32, ownedBy processID: Int32, in windows: [ScreenWindow], ownProcess: Int32, displays: [CGRect]
    ) {
        guard let index = windows.firstIndex(where: { $0.id == id }), windows[index].processID == processID
        else { return nil }
        let dock = windows.first { $0.layer == Self.dockLayer }?.processID
        let bounds = windows[index].bounds
        self.bounds = bounds
        covers = windows[..<index].filter { window in
            (0..<Self.dockLayer).contains(window.layer) && window.bounds.intersects(bounds)
                && window.processID != processID && window.processID != dock
                && !(window.layer > 0 && window.processID == ownProcess)
                && !(window.layer > 0 && displays.contains { window.bounds.contains($0) })
        }.map(\.bounds)
    }

    init(bounds: CGRect, covers: [CGRect] = []) {
        self.bounds = bounds
        self.covers = covers
    }

    static let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
}

/// What shows around a window while it is recorded, on one display: only the window is bright,
/// where no other window covers it, and the brackets are just outside the window's own corners.
struct WindowSurround: Equatable {
    /// A display, in screen points.
    let display: CGRect
    /// The window recorded, in points from the display's bottom-left corner. It may reach past
    /// the display.
    let window: CGRect
    /// The windows in front of it, in the same points.
    let covers: [CGRect]

    /// One for each display that shows part of the window. `spansDisplays` when macOS shows a
    /// window on every display it reaches, and not only on the one with most of it.
    ///
    /// A window that fills a display has none there: nothing is outside it. In full screen it
    /// leaves out the strip beside the camera, as high as `notch` says.
    static func all(
        around place: WindowPlace, displays: [BarDisplay], mainDisplayHeight: CGFloat, spansDisplays: Bool
    ) -> [WindowSurround] {
        var onEach: [(surround: WindowSurround, shows: CGFloat, isFull: Bool)] = []
        for display in displays {
            let local = { (bounds: CGRect) in
                AreaSelection.localFrame(
                    windowBounds: bounds, display: display.frame, mainDisplayHeight: mainDisplayHeight)
            }
            let surround = WindowSurround(
                display: display.frame, window: local(place.bounds), covers: place.covers.map(local))
            let part = surround.window.intersection(surround.whole)
            guard part.width > 0, part.height > 0 else { continue }
            var usable = surround.whole
            usable.size.height -= display.notch
            onEach.append((surround, part.width * part.height, surround.window.contains(usable)))
        }
        let most = onEach.map(\.shows).max()
        let shown = spansDisplays ? onEach : Array(onEach.filter { $0.shows == most }.prefix(1))
        return shown.filter { !$0.isFull }.map(\.surround)
    }

    /// The display, in its own points.
    private var whole: CGRect { CGRect(origin: .zero, size: display.size) }

    /// What is dark, in parts that don't overlap: the display around the window, then what
    /// other windows cover of it.
    var dark: [CGRect] {
        let bright = window.intersection(whole)
        return whole.without(bright) + Self.joined(covers.map { $0.intersection(bright) })
    }

    /// The space `rects` cover together, in parts that don't overlap: row by row between their
    /// edges, so that many on top of each other still give few parts.
    private static func joined(_ rects: [CGRect]) -> [CGRect] {
        let rects = rects.filter { $0.width > 0 && $0.height > 0 }.sorted { $0.minX < $1.minX }
        let edges = Set(rects.flatMap { [$0.minY, $0.maxY] }).sorted()
        var parts: [CGRect] = []
        for (bottom, top) in zip(edges, edges.dropFirst()) {
            var row: [CGRect] = []
            for rect in rects where rect.minY <= bottom && rect.maxY >= top {
                if let last = row.last, rect.minX <= last.maxX {
                    row[row.count - 1].size.width = max(last.maxX, rect.maxX) - last.minX
                } else {
                    row.append(CGRect(x: rect.minX, y: bottom, width: rect.width, height: top - bottom))
                }
            }
            parts += row
        }
        return parts
    }

    /// One window the size of the display. It lies over the window too, which is filmed alone.
    var pane: SurroundPane {
        SurroundPane(
            frame: display, dark: dark, arms: SurroundArms(around: window, in: whole, on: whole), staysPut: false)
    }
}

/// Follows the window being recorded, for the dark around it. macOS tells no app that another
/// app's window has moved, so its place is read again and again: ten times a second, and on
/// every frame of the display while it moves or a mouse button is down. Reads places, layers
/// and owners only, never a title, and keeps the last answer until it stops.
@MainActor
final class WindowFollower: NSObject {
    /// Called when the window, or one in front of it, has moved, opened or gone.
    var onChange: () -> Void = {}
    /// Where the window is. Nothing while it can't be seen: minimised, hidden, on another
    /// Space or closed.
    private(set) var place: WindowPlace?
    /// Tests replace it.
    var read: @MainActor (WindowChoice) -> WindowPlace? = WindowFollower.find

    private var window: WindowChoice?
    private var timer: Timer?
    private var link: CADisplayLink?
    private var movedAt = Date.distantPast

    var isFollowing: Bool { window != nil }
    /// Whether it reads on every frame.
    var isFast: Bool { link != nil }

    /// How often a window that stays where it is is read.
    static let readEvery: TimeInterval = 0.1
    /// How long after its last move it is still read on every frame.
    var settles: TimeInterval = 0.5

    /// Follows `window` until `stop`. Nothing changes if it does already.
    func follow(_ window: WindowChoice) {
        guard self.window != window else { return }
        stop()
        self.window = window
        place = read(window)
        let timer = Timer(timeInterval: Self.readEvery, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        window = nil
        place = nil
        timer?.invalidate()
        timer = nil
        slowDown()
        movedAt = .distantPast
    }

    /// Reads again now. `quietly` when whoever asks looks at `place` right after.
    func look(quietly: Bool = false) {
        guard let window else { return }
        let now = read(window)
        if now != place {
            place = now
            movedAt = .now
            if !quietly { onChange() }
        }
        // Stopped by what it told.
        guard isFollowing else { return }
        if place != nil, Date.now.timeIntervalSince(movedAt) < settles || NSEvent.pressedMouseButtons != 0 {
            hurry()
        } else {
            slowDown()
        }
    }

    private func hurry() {
        guard isFollowing, link == nil, let screen = screen ?? NSScreen.screens.first else { return }
        let link = screen.displayLink(target: self, selector: #selector(frame))
        // A recording has no more frames than this. The timer goes on too: a link stops with
        // its display.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// A display that shows the window.
    private var screen: NSScreen? {
        guard let bounds = place?.bounds, let main = NSScreen.screens.first else { return nil }
        return NSScreen.screens.first { screen in
            let local = AreaSelection.localFrame(
                windowBounds: bounds, display: screen.frame, mainDisplayHeight: main.frame.height)
            return local.intersects(CGRect(origin: .zero, size: screen.frame.size))
        }
    }

    /// The display link holds this until it is invalidated here.
    private func slowDown() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ link: CADisplayLink) { look() }

    /// Asks the window server for the window and those in front of it, not for all that are open.
    static func find(_ window: WindowChoice) -> WindowPlace? {
        let list =
            CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .optionIncludingWindow], CGWindowID(window.id))
            as? [[String: Any]] ?? []
        let isOnScreen = list.contains {
            $0[kCGWindowNumber as String] as? UInt32 == window.id && $0[kCGWindowIsOnscreen as String] as? Bool == true
        }
        guard isOnScreen else { return nil }
        return WindowPlace(
            of: window.id, ownedBy: window.processID, in: WindowPickerController.windows(list, named: false),
            ownProcess: ProcessInfo.processInfo.processIdentifier, displays: displays())
    }

    /// The displays, in the window server's points.
    private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }
}
