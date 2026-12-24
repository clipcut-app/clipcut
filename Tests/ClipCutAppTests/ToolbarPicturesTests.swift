import AppKit
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// TEMPORARY, not for merging: prints pictures of the toolbar's readout and a picker's plate.
@MainActor struct ToolbarPicturesTests {
    func save(_ name: String, _ view: NSView) throws {
        let size = view.bounds.size
        let picture = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        picture.size = size
        view.cacheDisplay(in: view.bounds, to: picture)
        if let out = ProcessInfo.processInfo.environment["CLIPCUT_GOLDEN_FAILURES"] {
            try FileManager.default.createDirectory(at: URL(filePath: out), withIntermediateDirectories: true)
            let data = try #require(picture.representation(using: .png, properties: [:]))
            try data.write(to: URL(filePath: out).appending(path: "toolbar-\(name).actual.png"))
        }
    }

    func draw(_ name: String, _ change: (RecorderToolbarModel) -> Void) async throws {
        let defaults = try #require(UserDefaults(suiteName: "ToolbarPictures-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        model.hasScreenAccess = true
        change(model)
        let host = NSHostingView(
            rootView: RecordingToolbarView(model: model, onClose: {}, onRecord: {}, onMoved: {}))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: ToolbarPlacement.barSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try save(name, host)
        func hit(_ x: CGFloat, _ y: CGFloat) -> String {
            host.hitTest(host.convert(CGPoint(x: x, y: y), to: host.superview)).map { "\(type(of: $0))" } ?? "nil"
        }
        print("toolbar-\(name): record \(hit(670, 46)), source \(hit(450, 44)), gap \(hit(402, 46))")
    }

    @Test func pictures() async throws {
        try await draw("one-line") {
            $0.displayName = "Studio Display"; $0.hasOtherDisplays = true
        }
        try await draw("two-lines") {
            $0.displayName = "Built-in Retina Display"; $0.hasOtherDisplays = true
        }
        try await draw("two-lines-no-list") { $0.displayName = "Built-in Retina Display" }
        try await draw("cut-display") {
            $0.displayName = "Conference room projector on the third floor (2)"
            $0.hasOtherDisplays = true
        }
        try await draw("cut-window") {
            $0.mode = .window
            $0.window = WindowChoice(id: 7, processID: 1, app: "Safari", title: "Release notes for the next version")
        }
        try await draw("area-off") { $0.mode = .area }
        let frame = CGRect(x: 0, y: 0, width: 900, height: 560)
        let display = BarDisplay(id: "a", name: "Built-in Retina Display", frame: frame, visible: frame)
        let plate = DisplayPickerView(display: display, isCurrent: true)
        plate.windowFrame = plate.insideEdge
        try save("plate", plate)
        plate.windowFrame = nil
        plate.toolbar = CGRect(x: 70, y: 240, width: 760, height: 92)
        try save("plate-over-toolbar", plate)
        Issue.record("Not a failure: this prints the pictures above.")
    }
}
