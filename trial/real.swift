import AppKit
import ScreenCaptureKit
// Films a small TextEdit window in three ways, with its Save panel, a menu and a drag.
final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock(); var last: CVPixelBuffer?; var all: [CVPixelBuffer] = []; var keeps = false
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) { if let p = b.imageBuffer { lock.withLock { last = p; if keeps, all.count < 200 { all.append(duplicate(p)) } } } }
}
func show(_ name: String, _ image: CGImage) {
    let w = 420, h = image.height * 420 / image.width
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    print("PICTURE \(name) \(NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.6])!.base64EncodedString())")
}

func duplicate(_ p: CVPixelBuffer) -> CVPixelBuffer {
    var out: CVPixelBuffer?
    CVPixelBufferCreate(nil, CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p), kCVPixelFormatType_32BGRA, nil, &out)
    CVPixelBufferLockBaseAddress(p, .readOnly); CVPixelBufferLockBaseAddress(out!, [])
    for y in 0..<CVPixelBufferGetHeight(p) { memcpy(CVPixelBufferGetBaseAddress(out!)! + y * CVPixelBufferGetBytesPerRow(out!), CVPixelBufferGetBaseAddress(p)! + y * CVPixelBufferGetBytesPerRow(p), CVPixelBufferGetWidth(p) * 4) }
    CVPixelBufferUnlockBaseAddress(p, .readOnly); CVPixelBufferUnlockBaseAddress(out!, [])
    return out!
}
func black(_ p: CVPixelBuffer) -> Int {
    CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(p); var n = 0
    for y in 0..<CVPixelBufferGetHeight(p) { for x in 0..<CVPixelBufferGetWidth(p) { let i = y * row + x * 4; if base[i] < 8, base[i + 1] < 8, base[i + 2] < 8 { n += 1 } } }
    return n
}
func image(_ p: CVPixelBuffer) -> CGImage { let ci = CIImage(cvPixelBuffer: p); return CIContext().createCGImage(ci, from: ci.extent)! }
func bounds(_ w: [String: Any]) -> CGRect { CGRect(dictionaryRepresentation: w["kCGWindowBounds"] as! CFDictionary)! }
func windows(_ pid: pid_t) -> [[String: Any]] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter { ($0["kCGWindowOwnerPID"] as? Int32) == pid }
}
func place(_ pid: pid_t, _ id: CGWindowID) -> CGRect { bounds(windows(pid).first { $0["kCGWindowNumber"] as! CGWindowID == id }!) }
@discardableResult func run(_ tool: String, _ arguments: [String]) throws -> Int32 {
    let p = Process(); p.executableURL = URL(filePath: tool); p.arguments = arguments; try p.run(); p.waitUntilExit(); return p.terminationStatus
}
@main struct Real {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        await MainActor.run { _ = NSApplication.shared.setActivationPolicy(.accessory) }
        print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        for (k, v) in [("WidthInChars", "46"), ("HeightInChars", "14")] { try run("/usr/bin/defaults", ["write", "com.apple.TextEdit", k, "-int", v]) }
        try run("/usr/bin/open", ["-a", "TextEdit", "--args", "-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO"])
        try await Task.sleep(for: .seconds(6))
        try run("/usr/bin/open", ["-a", "TextEdit"])
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first!.processIdentifier
        let main = windows(pid).first { $0["kCGWindowLayer"] as? Int == 0 && bounds($0).height > 100 }!, id = main["kCGWindowNumber"] as! CGWindowID
        func now() -> CGRect { place(pid, id) }
        func press(_ key: CGKeyCode, _ flags: CGEventFlags = []) { for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!; e.flags = flags; e.post(tap: .cghidEventTap) } }
        func mouse(_ type: CGEventType, _ at: CGPoint, _ button: CGMouseButton = .left) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: button)!.post(tap: .cghidEventTap) }
        func drag(from: CGPoint, by: CGFloat) async throws {
            mouse(.mouseMoved, from); try await Task.sleep(for: .milliseconds(200)); mouse(.leftMouseDown, from)
            for n in 1...60 { try await Task.sleep(for: .milliseconds(16)); mouse(.leftMouseDragged, CGPoint(x: from.x + by * CGFloat(n) / 60, y: from.y + abs(by) / 4 * CGFloat(n) / 60)) }
            mouse(.leftMouseUp, CGPoint(x: from.x + by, y: from.y + abs(by) / 4)); try await Task.sleep(for: .milliseconds(500))
        }
        // Some text.
        for key: CGKeyCode in [17, 4, 14, 49, 12, 32, 34, 8, 40] { press(key); try await Task.sleep(for: .milliseconds(60)) }
        // Away from the corner.
        try await drag(from: CGPoint(x: now().midX, y: now().minY + 12), by: 240)
        print("window \(now())")
        for way in ["alone", "cut", "others"] {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let window = content.windows.first { $0.windowID == id }!
            let filter = way == "others" ? SCContentFilter(display: content.displays.first!, excludingApplications: content.applications.filter { $0.processID != pid }, exceptingWindows: []) : SCContentFilter(desktopIndependentWindow: window)
            let size = now().size, s = SCStreamConfiguration(); s.width = Int(size.width) * 2; s.height = Int(size.height) * 2
            s.showsCursor = false; s.scalesToFit = true; s.minimumFrameInterval = CMTime(value: 1, timescale: 60); s.pixelFormat = kCVPixelFormatType_32BGRA
            if way == "cut" { s.sourceRect = CGRect(origin: .zero, size: size) }
            if way == "others" { s.sourceRect = now() }
            let output = Output(), stream = SCStream(filter: filter, configuration: s, delegate: nil)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: way)); try await stream.startCapture()
            let known = Set(windows(pid).map { $0["kCGWindowNumber"] as! CGWindowID })
            nonisolated(unsafe) let (settings, running) = (s, stream)
            let follow = Task.detached {
                while !Task.isCancelled {
                    let own = place(pid, id); var want = settings.sourceRect
                    if way == "others" { want = own } else if way == "cut" {
                        let all = windows(pid).filter { !known.contains($0["kCGWindowNumber"] as! CGWindowID) && $0["kCGWindowLayer"] as? Int == 0 }.reduce(own) { $0.union(bounds($1)) }
                        want = CGRect(x: own.minX - all.minX, y: own.minY - all.minY, width: own.width, height: own.height)
                    }
                    if want != settings.sourceRect { settings.sourceRect = want; try? await running.updateConfiguration(settings) }
                    try? await Task.sleep(for: .milliseconds(6))
                }
            }
            func film(_ name: String) { if let p = output.lock.withLock({ output.last }) { print("SCENE \(way)-\(name): window \(now()), \(black(p)) black, its windows \(windows(pid).map { "\($0["kCGWindowLayer"]!) \(bounds($0))" })"); show("\(way)-\(name)", image(p)) } }
            func screen(_ name: String) async throws {
                guard way == "alone" else { return }
                let d = content.displays.first!, c = SCStreamConfiguration(); c.width = d.width; c.height = d.height; c.showsCursor = true
                show("screen-\(name)", try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: c))
            }
            try await Task.sleep(for: .seconds(1)); film("plain")
            let w = now(), at = CGPoint(x: w.maxX - 60, y: w.maxY - 50)
            mouse(.mouseMoved, at); try await Task.sleep(for: .milliseconds(200)); mouse(.rightMouseDown, at, .right); mouse(.rightMouseUp, at, .right)
            try await Task.sleep(for: .seconds(2)); film("menu"); try await screen("menu"); press(53); try await Task.sleep(for: .seconds(1)); press(53)
            try await Task.sleep(for: .seconds(1)); press(1, .maskCommand); try await Task.sleep(for: .seconds(3)); film("save"); try await screen("save"); press(53)
            try await Task.sleep(for: .seconds(2)); output.lock.withLock { output.all = []; output.keeps = true }
            try await drag(from: CGPoint(x: now().midX, y: now().minY + 12), by: 250)
            let frames = output.lock.withLock { output.keeps = false; return output.all }
            let blacks = frames.map(black)
            if let worst = blacks.indices.max(by: { blacks[$0] < blacks[$1] }) { print("DRAG \(way): \(frames.count) frames, black \(blacks)"); show("\(way)-drag", image(frames[worst])) }
            try await drag(from: CGPoint(x: now().midX, y: now().minY + 12), by: -250)
            // Back up, since each drag goes down a little.
            print("window \(now())")
            follow.cancel(); try await stream.stopCapture(); try await Task.sleep(for: .seconds(1))
        }
        try run("/usr/bin/killall", ["-9", "TextEdit"])
    }
}
