import AppKit
import ScreenCaptureKit
// Opens a Save panel in TextEdit and Preview, says who owns it, and films the app's window alone.
final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock(); var last: CVPixelBuffer?
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) { if let p = b.imageBuffer { lock.withLock { last = p } } }
}
func show(_ name: String, _ image: CGImage) {
    let w = 420, h = image.height * 420 / image.width
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    print("PICTURE \(name) \(NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.6])!.base64EncodedString())")
}
func list(_ title: String) -> [[String: Any]] {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    print("LIST \(title)")
    for w in all {
        let b = w["kCGWindowBounds"] as! [String: Any], pid = w["kCGWindowOwnerPID"] as! Int32
        print("  \(w["kCGWindowNumber"]!) pid \(pid) \(w["kCGWindowOwnerName"] ?? "?") (\(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "-")) layer \(w["kCGWindowLayer"]!) \(b["X"]!),\(b["Y"]!) \(b["Width"]!)x\(b["Height"]!)")
    }
    return all
}
@main struct Panel {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        await MainActor.run { _ = NSApplication.shared.setActivationPolicy(.accessory) }
        print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        for app in ["TextEdit", "Preview"] {
            let open = Process(); open.executableURL = URL(filePath: "/usr/bin/open")
            open.arguments = app == "TextEdit" ? ["-a", "TextEdit", "--args", "-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO"] : ["-a", "Preview", CommandLine.arguments[1]]
            try open.run(); open.waitUntilExit()
            try await Task.sleep(for: .seconds(app == "Preview" ? 15 : 6))
            let before = list("\(app) before")
            guard let main = before.first(where: { ($0["kCGWindowOwnerName"] as? String) == app && $0["kCGWindowLayer"] as? Int == 0 }) else { print("NO WINDOW of \(app)"); show("\(app)-none", try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: try await SCShareableContent.current.displays.first!, excludingWindows: []), configuration: SCStreamConfiguration())); continue }
            let id = main["kCGWindowNumber"] as! CGWindowID
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let filter = SCContentFilter(desktopIndependentWindow: content.windows.first { $0.windowID == id }!)
            let s = SCStreamConfiguration(); s.width = Int(filter.contentRect.width); s.height = Int(filter.contentRect.height)
            s.showsCursor = false; s.scalesToFit = true; s.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            let output = Output(), stream = SCStream(filter: filter, configuration: s, delegate: nil)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: app)); try await stream.startCapture()
            try await Task.sleep(for: .seconds(1))
            let front = Process(); front.executableURL = URL(filePath: "/usr/bin/open"); front.arguments = ["-a", app]; try front.run(); front.waitUntilExit()
            try await Task.sleep(for: .seconds(2))
            print("may post \(CGPreflightPostEventAccess()), in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
            // A key by its number: 0 is A, 1 is S.
            func press(_ key: CGKeyCode, _ flags: CGEventFlags) { for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!; e.flags = flags; e.post(tap: .cghidEventTap) } }
            if app == "TextEdit" { press(0, []); press(0, []); try await Task.sleep(for: .seconds(1)); press(1, .maskCommand) } else { press(1, [.maskCommand, .maskShift, .maskAlternate]) }
            try await Task.sleep(for: .seconds(6))
            _ = list("\(app) with its panel")
            let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .optionIncludingWindow], id) as? [[String: Any]] ?? []
            print("ABOVE \(above.map { "\($0["kCGWindowNumber"]!) pid \($0["kCGWindowOwnerPID"]!) layer \($0["kCGWindowLayer"]!)" })")
            if let p = output.lock.withLock({ output.last }) { let ci = CIImage(cvPixelBuffer: p); show("\(app)-film", CIContext().createCGImage(ci, from: ci.extent)!) }
            let d = content.displays.first!, c = SCStreamConfiguration(); c.width = d.width; c.height = d.height
            show("\(app)-display", try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingWindows: []), configuration: c))
            try? await stream.stopCapture()
            let quit = Process(); quit.executableURL = URL(filePath: "/usr/bin/killall"); quit.arguments = [app]; try quit.run(); quit.waitUntilExit()
        }
    }
}
