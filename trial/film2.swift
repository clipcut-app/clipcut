import AppKit
import ScreenCaptureKit
// Films the subject's window in several ways, and says what each holds.
final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock(); var last: CVPixelBuffer?; var frames = 0; var scale = 0.0; var edges: [(Int, Int)] = []
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let p = b.imageBuffer else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first ?? [:]
        let e = teal(p)
        lock.withLock { last = p; frames += 1; scale = info[.contentScale] as? Double ?? 0; edges.append((e.minX, e.maxX)) }
    }
}
/// The first and last teal pixel in the middle row that the extra windows leave free, and in the column near the left edge.
func teal(_ p: CVPixelBuffer) -> (minX: Int, maxX: Int, minY: Int, maxY: Int) {
    CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(p)
    let (w, h) = (CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p))
    func isTeal(_ x: Int, _ y: Int) -> Bool { let i = y * row + x * 4; return base[i + 2] < 70 && base[i + 1] > 110 && base[i] > 110 }
    let xs = (0..<w).filter { isTeal($0, h * 4 / 5) }, ys = (0..<h).filter { isTeal(w / 25, $0) }
    return (xs.first ?? -1, xs.last ?? -1, ys.first ?? -1, ys.last ?? -1)
}
func picture(_ b: CVPixelBuffer) -> CGImage { let ci = CIImage(cvPixelBuffer: b); return CIContext().createCGImage(ci, from: ci.extent)! }
func red(_ p: CVPixelBuffer) -> Double {
    CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(p)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(p)
    let (w, h) = (CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p)); var n = 0
    for y in 0..<h { for x in 0..<w { let i = y * row + x * 4; if base[i + 2] > 190 && base[i + 1] < 80 && base[i] < 80 { n += 1 } } }
    return Double(n) / Double(w * h)
}
func show(_ name: String, _ image: CGImage) {
    let w = 420, h = image.height * 420 / image.width
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    print("PICTURE \(name) \(NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .jpeg, properties: [.compressionFactor: 0.6])!.base64EncodedString())")
}
func bounds(_ id: CGWindowID) -> CGRect {
    let one = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
    return CGRect(dictionaryRepresentation: one!["kCGWindowBounds"] as! CFDictionary)!
}
@main struct Film {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Another app's window in front of part of the subject.
        let cover = await MainActor.run { () -> NSWindow in
            NSApplication.shared.setActivationPolicy(.accessory)
            let p = NSWindow(contentRect: NSRect(x: 100, y: 120, width: 150, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
            p.backgroundColor = .yellow; p.isReleasedWhenClosed = false; p.level = .floating; return p
        }
        let subject = Process(); subject.executableURL = URL(filePath: CommandLine.arguments[1])
        let (input, out) = (Pipe(), Pipe()); subject.standardInput = input; subject.standardOutput = out
        try subject.run()
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        let id = CGWindowID(line.split(whereSeparator: { " \n".contains($0) })[1])!
        func say(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }
        try await Task.sleep(for: .seconds(2))
        print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        var newcomer: (Process, Pipe)?
        for way in ["alone", "alone-cut", "only", "others", "others-except"] {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let window = content.windows.first { $0.windowID == id }!, display = content.displays.first!
            let filter: SCContentFilter = switch way {
            case "alone", "alone-cut": SCContentFilter(desktopIndependentWindow: window)
            case "app": SCContentFilter(display: display, including: [window.owningApplication!], exceptingWindows: [])
            case "others", "others-except":
                SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID != window.owningApplication!.processID },
                    exceptingWindows: way == "others" ? [] : content.windows.filter { $0.owningApplication?.processID == subject.processIdentifier && $0.windowID != id })
            default: SCContentFilter(display: display, including: [window])
            }
            let s = SCStreamConfiguration()
            s.width = 600; s.height = 432; s.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            s.showsCursor = false; s.pixelFormat = kCVPixelFormatType_32BGRA; s.colorSpaceName = CGColorSpace.sRGB; s.scalesToFit = true
            if way == "children" { s.includeChildWindows = true }
            if !way.hasPrefix("alone") { s.sourceRect = bounds(id) }
            if way == "alone-cut" { s.sourceRect = CGRect(x: 0, y: 0, width: 600, height: 432) }
            let output = Output(), stream = SCStream(filter: filter, configuration: s, delegate: nil)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: way))
            do { try await stream.startCapture() } catch { print("WAY \(way) refused: \(error)"); continue }
            for kind in ["nothing", "sheet", "palette", "child", "outside", "wide", "newapp", "lowmenu"] {
                if kind == "cover" { await MainActor.run { cover.orderFrontRegardless(); CATransaction.flush() } } else if kind == "newapp" {
                    // An app that starts during the recording, with its window over the subject's.
                    let p = Process(); p.executableURL = URL(filePath: CommandLine.arguments[2]); let i = Pipe(); p.standardInput = i; p.standardOutput = Pipe(); try p.run()
                    newcomer = (p, i)
                } else if kind != "nothing" { say(kind) }
                try await Task.sleep(for: .seconds(2))
                if kind == "edge", !way.hasPrefix("alone") { s.sourceRect = bounds(id); try? await stream.updateConfiguration(s); try await Task.sleep(for: .seconds(0.5)) }
                let (last, n, scale) = output.lock.withLock { (output.last, output.frames, output.scale) }
                if let last {
                    let t = teal(last)
                    print("WAY \(way) \(kind): \(n) frames, scale \(scale), teal x \(t.minX)-\(t.maxX) y \(t.minY)-\(t.maxY), red \(red(last))")
                    show("\(way)-\(kind)", picture(last))
                    if kind == "nothing" { show("\(way)-buttons", picture(last).cropping(to: CGRect(x: 0, y: 0, width: 140, height: 40))!) }
                } else { print("WAY \(way) \(kind): no frame") }
                if kind == "cover" { await MainActor.run { cover.orderOut(nil); CATransaction.flush() } } else if kind == "lowmenu" { try await Task.sleep(for: .seconds(3.5)) } else if kind == "newapp" { newcomer?.0.terminate() } else if kind != "nothing" { say(kind + "-off") }
                try await Task.sleep(for: .seconds(1))
                if kind == "edge", !way.hasPrefix("alone") { s.sourceRect = bounds(id); try? await stream.updateConfiguration(s) }
            }
            // Followed as it moves, by asking for another part of the display each time.
            if way != "alone-cut" {
                say("move"); try await Task.sleep(for: .seconds(0.5))
                output.lock.withLock { output.edges = [] }
                var took: [Duration] = [], failed = 0, was = CGRect.zero
                let end = ContinuousClock.now + .seconds(5)
                while ContinuousClock.now < end {
                    let now = bounds(id)
                    if way != "alone", now != was {
                        was = now; s.sourceRect = now
                        let start = ContinuousClock.now
                        do { try await stream.updateConfiguration(s) } catch { failed += 1 }
                        took.append(ContinuousClock.now - start)
                    }
                    try await Task.sleep(for: .milliseconds(4))
                }
                let edges = output.lock.withLock { output.edges }; took.sort()
                // At the right place the teal begins at 0 and ends at 599.
                let off = edges.map { $0.0 > 1 ? $0.0 : $0.1 - 599 }.map(abs).sorted()
                print("MOVE \(way): \(edges.count) frames in 5 s, off by median \(off.isEmpty ? -1 : off[off.count / 2]) px, most \(off.last ?? -1), \(off.filter { $0 > 1 }.count) off by more than 1; \(took.count) changes, \(failed) failed, median \(took.isEmpty ? .zero : took[took.count / 2]), slowest \(took.last ?? .zero)")
                say("move-off"); try await Task.sleep(for: .seconds(0.5))
            }
            try await stream.stopCapture(); try await Task.sleep(for: .seconds(2.5))
        }
        subject.terminate()
    }
}
