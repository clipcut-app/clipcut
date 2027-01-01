import AppKit
import ScreenCaptureKit
// Films the subject's window in several ways, and says what each holds.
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


func filmed(_ b: CMSampleBuffer) -> (CGSize, CGRect, Double)? {
    guard let i = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first, let c = i[.contentRect], let r = CGRect(dictionaryRepresentation: c as! CFDictionary), let s = i[.contentScale] as? Double else { return nil }
    return (CGSize(width: (r.width / s).rounded(), height: (r.height / s).rounded()), r, i[.scaleFactor] as? Double ?? -1)
}
func windows(_ pid: pid_t) -> [String] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter { ($0["kCGWindowOwnerPID"] as? Int32) == pid }.map { let r = CGRect(dictionaryRepresentation: $0["kCGWindowBounds"] as! CFDictionary)!; return "\($0["kCGWindowNumber"]!):\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)) a\($0["kCGWindowAlpha"]!)" }
}
final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock(); var last: CVPixelBuffer?; var lines: [String] = []; var was = ""; var n = 0; var idle = 0; let pid: pid_t; var t0 = 0.0
    init(pid: pid_t) { self.pid = pid }
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let p = b.imageBuffer else { lock.withLock { idle += 1 }; return }
        let list = windows(pid), f = filmed(b), e = teal(p)
        let now = "filmed \(f.map { "\(Int($0.0.width))x\(Int($0.0.height)) factor \($0.2)" } ?? "-") teal from \(e.minX),\(e.minY) windows \(list.joined(separator: " | "))"
        lock.withLock { last = p; if n == 0 { t0 = b.presentationTimeStamp.seconds }; if now != was { lines.append("    \(n) +\(Int((b.presentationTimeStamp.seconds - t0) * 1000)) ms \(now)"); was = now }; n += 1 }
    }
}
@main struct Film {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        await MainActor.run { _ = NSApplication.shared }
        let subject = Process(); subject.executableURL = URL(filePath: CommandLine.arguments[1])
        let (input, out) = (Pipe(), Pipe()); subject.standardInput = input; subject.standardOutput = out
        try subject.run()
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        let id = CGWindowID(line.split(whereSeparator: { " \n".contains($0) })[1])!
        func say(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }
        try await Task.sleep(for: .seconds(2))
        say("small"); try await Task.sleep(for: .seconds(1))
        print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        for still in [false, true] {
            if still { say("still"); try await Task.sleep(for: .seconds(1)) }
            let window = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows.first { $0.windowID == id }!
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = filter.contentRect.size, s = SCStreamConfiguration()
            s.width = Int(size.width); s.height = Int(size.height); s.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            s.showsCursor = false; s.pixelFormat = kCVPixelFormatType_32BGRA; s.colorSpaceName = CGColorSpace.sRGB; s.scalesToFit = true
            let output = Output(pid: subject.processIdentifier), stream = SCStream(filter: filter, configuration: s, delegate: nil)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "film")); try await stream.startCapture()
            for kind in ["nothing", "bigsheet", "leftpop", "left"] {
                func report(_ name: String) { let (l, n, i) = output.lock.withLock { defer { output.lines = []; output.was = ""; output.n = 0; output.idle = 0 }; return (output.lines, output.n, output.idle) }; print("FILM \(still ? "still " : "")\(name): \(n) frames, \(i) idle"); for x in l.prefix(40) { print(x) } }
                try await Task.sleep(for: .milliseconds(500)); report("before \(kind)")
                if kind != "nothing" { say(kind) }
                try await Task.sleep(for: .milliseconds(1500)); report(kind)
                if let b = try? await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: s) { print("SHOT \(kind): filmed \(filmed(b).map { "\($0)" } ?? "nothing said"), teal \(b.imageBuffer.map { "\(teal($0))" } ?? "-")") }
                // Now cut, as the fix would, and see whether a still window gives a new picture.
                let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter { ($0["kCGWindowOwnerPID"] as? Int32) == subject.processIdentifier }.map { CGRect(dictionaryRepresentation: $0["kCGWindowBounds"] as! CFDictionary)! }
                let own = bounds(id), all = list.reduce(own) { $0.union($1) }
                s.sourceRect = CGRect(x: own.minX - all.minX, y: own.minY - all.minY, width: own.width, height: own.height)
                try await stream.updateConfiguration(s); try await Task.sleep(for: .milliseconds(700)); report("\(kind) cut to \(s.sourceRect)")
                if let p = output.lock.withLock({ output.last }) { show("\(still ? "still-" : "")\(kind)", picture(p)) }
                s.sourceRect = .zero; try await stream.updateConfiguration(s); try await Task.sleep(for: .milliseconds(700)); report("\(kind) not cut again")
                if kind != "nothing" { say(kind + "-off") }
                try await Task.sleep(for: .seconds(1)); report("\(kind) gone")
            }
            try await stream.stopCapture(); try await Task.sleep(for: .seconds(1))
        }
        subject.terminate()
    }
}
