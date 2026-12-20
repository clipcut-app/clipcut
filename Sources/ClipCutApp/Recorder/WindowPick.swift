import Foundation

/// A window another app has on screen, as the window picker sees it. Bounds are in global
/// points from the top-left of the main display, as the window server gives them.
struct ScreenWindow: Equatable, Sendable {
    var id: UInt32
    var processID: Int32
    /// 0 for ordinary windows; menus, the Dock and panels sit on other layers.
    var layer: Int
    var bounds: CGRect
    var app: String
    var title: String
}

/// Finds the window under the pointer for the window picker: the frontmost ordinary window
/// of another app that is big enough to film.
enum WindowPick {
    /// Smaller windows are tool tips, badges and other bits, not something to film.
    static let smallestSide: CGFloat = 64

    /// `windows` front to back, as the window server lists them. `point` in the same
    /// global points as their bounds.
    static func window(at point: CGPoint, in windows: [ScreenWindow], ownProcess: Int32) -> ScreenWindow? {
        windows.first { window in
            window.bounds.contains(point)
        }.flatMap { front in
            // The frontmost window under the pointer decides, even if it cannot be filmed:
            // a menu or ClipCut's own bar over a window does not pick the window below.
            isFilmable(front, ownProcess: ownProcess) ? front : nil
        }
    }

    static func isFilmable(_ window: ScreenWindow, ownProcess: Int32) -> Bool {
        window.layer == 0 && window.processID != ownProcess
            && window.bounds.width >= smallestSide && window.bounds.height >= smallestSide
    }

    /// What the toolbar's readout names: the app, and the window's title when it has one.
    static func choice(for window: ScreenWindow) -> WindowChoice {
        WindowChoice(id: window.id, processID: window.processID, app: window.app, title: window.title)
    }
}
