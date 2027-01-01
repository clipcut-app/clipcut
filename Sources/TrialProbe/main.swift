import AppKit
import CoreVideo
import Synchronization

@testable import ClipCutCapture

func green(_ picture: CVPixelBuffer) -> (CGRect?, Int) {
    CVPixelBufferLockBaseAddress(picture, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
    guard CVPixelBufferGetPlaneCount(picture) == 2, let base = CVPixelBufferGetBaseAddressOfPlane(picture, 1)
    else { return (nil, 0) }
    let width = CVPixelBufferGetWidthOfPlane(picture, 1), height = CVPixelBufferGetHeightOfPlane(picture, 1)
    let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 1)
    let bytes = base.assumingMemoryBound(to: UInt8.self)
    var (left, top, right, bottom, count) = (width, height, -1, -1, 0)
    for y in 0..<height {
        for x in 0..<width where bytes[y * row + 2 * x] < 80 && bytes[y * row + 2 * x + 1] < 70 {
            (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y))
            count += 1
        }
    }
    guard right >= left else { return (nil, 0) }
    return (CGRect(x: left * 2, y: top * 2, width: (right - left + 1) * 2, height: (bottom - top + 1) * 2), count)
}

@MainActor func box(_ color: NSColor, _ size: NSSize) -> NSView {
    let box = NSBox(frame: NSRect(origin: .zero, size: size))
    box.boxType = .custom
    box.borderWidth = 0
    box.fillColor = color
    box.autoresizingMask = [.width, .height]
    return box
}

@MainActor enum Opened { static var windows: [NSWindow] = [] }

@MainActor func record(_ name: String, sheet: Bool, busy: Bool) async throws {
    print("== \(name)")
    let size = NSSize(width: 300, height: 240)
    let window = NSWindow(
        contentRect: NSRect(x: 360, y: 260, width: 300, height: 240),
        styleMask: sheet ? [.titled, .closable, .resizable] : .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let content = box(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), size) as! NSBox
    window.contentView = content
    window.makeKeyAndOrderFront(nil)
    try await Task.sleep(for: .milliseconds(1500))
    let id = DisplayCaptureSource.Window(id: CGWindowID(window.windowNumber), processID: getpid())
    var configuration = DisplayCaptureSource.Configuration(window: id, framesPerSecond: 30)
    configuration.allowsOwnWindow = true
    let source = try DisplayCaptureSource(configuration)
    let samples = try await source.start()
    let last = Mutex<String>("")
    let watching = Task.detached {
        for try await sample in samples {
            guard case .frame(let frame) = sample else { continue }
            let (bounds, count) = green(frame.pixelBuffer)
            let line = "\(bounds.map { "\($0)" } ?? "none") of \(CVPixelBufferGetWidth(frame.pixelBuffer))x\(CVPixelBufferGetHeight(frame.pixelBuffer)), \(count)"
            let isNew = last.withLock { old in
                defer { old = line }
                return old != line
            }
            if isNew { print("FRAME \(line)") }
        }
    }
    let ticking = Task { @MainActor in
        var step = 0
        while busy, !Task.isCancelled {
            step += 1
            content.fillColor = NSColor(srgbRed: 0, green: 1, blue: step.isMultiple(of: 2) ? 0.03 : 0, alpha: 1)
            try await Task.sleep(for: .milliseconds(33))
        }
    }
    try await Task.sleep(for: .seconds(1))
    print("-- opens")
    let other = NSWindow(
        contentRect: sheet
            ? NSRect(x: 0, y: 0, width: 500, height: 120)
            : NSRect(x: window.frame.minX - 60, y: window.frame.maxY - 50, width: 120, height: 90),
        styleMask: sheet ? .titled : .borderless, backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    other.contentView = box(.red, other.frame.size)
    if sheet { window.beginSheet(other, completionHandler: { _ in }) } else { window.addChildWindow(other, ordered: .above) }
    try await Task.sleep(for: .seconds(1))
    if !sheet {
        print("-- moves")
        other.setFrameOrigin(NSPoint(x: other.frame.minX - 20, y: other.frame.minY + 10))
        try await Task.sleep(for: .seconds(1))
        print("-- resizes")
        for step in 1...30 {
            var frame = window.frame
            frame.size.width = 300 + CGFloat(step * 4)
            window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(33))
        }
        try await Task.sleep(for: .seconds(1))
        print("-- a second window opens, and stays")
        let second = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 500, height: 400), styleMask: .titled, backing: .buffered,
            defer: false)
        second.isReleasedWhenClosed = false
        second.orderFrontRegardless()
        try await Task.sleep(for: .seconds(1))
        Opened.windows.append(second)
    }
    try await Task.sleep(for: .seconds(1))
    print("-- goes")
    if sheet {
        window.endSheet(other)
        other.orderOut(nil)
    } else {
        window.removeChildWindow(other)
        other.close()
    }
    try await Task.sleep(for: .seconds(2))
    print("-- stops")
    ticking.cancel()
    await source.stop()
    _ = try? await watching.value
    Opened.windows.forEach { $0.close() }
    Opened.windows = []
    window.close()
    try await Task.sleep(for: .milliseconds(300))
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
Task { @MainActor in
    do {
        for round in 1...2 {
            try await record("child, still, \(round)", sheet: false, busy: false)
            try await record("child, busy, \(round)", sheet: false, busy: true)
            try await record("sheet, still, \(round)", sheet: true, busy: false)
            try await record("sheet, busy, \(round)", sheet: true, busy: true)
        }
    } catch { print("FAILED \(error)") }
    exit(0)
}
app.run()
