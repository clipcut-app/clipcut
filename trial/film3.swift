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

struct Shot { var minX: Int; var minY: Int; var scale: Double; var content: CGRect; var bounding: CGRect; var screen: CGRect; var at: Double }
final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock(); var last: CVPixelBuffer?; var shots: [Shot] = []; var changed: (@Sendable (Shot) -> Void)?
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let p = b.imageBuffer else { return }
        let i = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first ?? [:]
        func rect(_ k: SCStreamFrameInfo) -> CGRect { (i[k] as! CFDictionary?).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .null }
        let e = teal(p)
        let shot = Shot(minX: e.minX, minY: e.minY, scale: i[.contentScale] as? Double ?? 0, content: rect(.contentRect), bounding: rect(.boundingRect), screen: rect(.screenRect), at: b.presentationTimeStamp.seconds)
        lock.withLock { last = p; shots.append(shot) }
        changed?(shot)
    }
}
@main struct Film {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let subject = Process(); subject.executableURL = URL(filePath: CommandLine.arguments[1])
        let (input, out) = (Pipe(), Pipe()); subject.standardInput = input; subject.standardOutput = out
        try subject.run()
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        let id = CGWindowID(line.split(whereSeparator: { " \n".contains($0) })[1])!
        func say(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }
        try await Task.sleep(for: .seconds(2))
        print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), window \(bounds(id))")
        for way in ["alone", "cut", "cut-wide", "follow"] {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let window = content.windows.first { $0.windowID == id }!
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let s = SCStreamConfiguration()
            s.width = 600; s.height = 432; s.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            s.showsCursor = false; s.pixelFormat = kCVPixelFormatType_32BGRA; s.colorSpaceName = CGColorSpace.sRGB; s.scalesToFit = true
            if way != "alone" { s.sourceRect = CGRect(x: 0, y: 0, width: bounds(id).width, height: bounds(id).height) }
            // Asks for a part that starts left of and above the window, to see where it is counted from.
            if way == "cut-wide" { s.sourceRect = CGRect(x: -60, y: -40, width: 600, height: 432) }
            let output = Output(), stream = SCStream(filter: filter, configuration: s, delegate: nil)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: way))
            try await stream.startCapture()
            for kind in ["nothing", "sheet", "child", "outside", "left", "wide", "lowmenu", "move", "left"] {
                let from = output.lock.withLock { output.shots.count }
                if kind != "nothing" { say(kind) }
                var told = ""
                let end = ContinuousClock.now + .seconds(2)
                var asked = s.sourceRect, calls = 0
                while ContinuousClock.now < end {
                    if way == "follow" {
                        // Every attached window of the subject, as the window list has them: here all its own.
                        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]])
                            .filter { ($0["kCGWindowOwnerPID"] as? Int32) == subject.processIdentifier && ($0["kCGWindowLayer"] as? Int) == 0 }
                            .map { CGRect(dictionaryRepresentation: $0["kCGWindowBounds"] as! CFDictionary)! }
                        let own = bounds(id), all = list.reduce(own) { $0.union($1) }
                        let want = CGRect(x: own.minX - all.minX, y: own.minY - all.minY, width: own.width, height: own.height)
                        if want != asked { asked = want; s.sourceRect = want; calls += 1; try await stream.updateConfiguration(s) }
                    }
                    try await Task.sleep(for: .milliseconds(8))
                }
                let (last, shots) = output.lock.withLock { (output.last, Array(output.shots[from...])) }
                var was = ""
                for (n, shot) in shots.enumerated() {
                    let now = "scale \(shot.scale) content \(shot.content) bounding \(shot.bounding) screen \(shot.screen.isNull ? "-" : "\(shot.screen)")"
                    let place = "teal from \(shot.minX),\(shot.minY)"
                    if now + place != was, told.count < 3000 { told += "\n    \(n) +\(Int((shot.at - shots[0].at) * 1000)) ms \(place) \(now)"; was = now + place }
                }
                print("WAY \(way) \(kind): \(shots.count) frames, \(calls) changes\(told)")
                if let last { show("\(way)-\(kind)", picture(last)) }
                if kind == "lowmenu" { try await Task.sleep(for: .seconds(3)) } else if kind != "nothing" { say(kind + "-off") }
                try await Task.sleep(for: .seconds(1))
            }
            try await stream.stopCapture(); try await Task.sleep(for: .seconds(1))
        }
        subject.terminate()
    }
}
