import AppKit
import CoreMedia
import ScreenCaptureKit

struct Event { var at: Double; var status: Int; var box: CGRect? }
let zero = DispatchTime.now().uptimeNanoseconds
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - zero) / 1e6 }

func box(_ p: CVPixelBuffer) -> CGRect? {
    CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    let base = CVPixelBufferGetBaseAddressOfPlane(p, 1)!.assumingMemoryBound(to: UInt8.self)
    let w = CVPixelBufferGetWidthOfPlane(p, 1), h = CVPixelBufferGetHeightOfPlane(p, 1), row = CVPixelBufferGetBytesPerRowOfPlane(p, 1)
    var l = w, t = h, r = -1, b = -1
    for y in 0..<h { for x in 0..<w where base[y * row + 2 * x] < 80 && base[y * row + 2 * x + 1] < 70 {
        l = min(l, x); t = min(t, y); r = max(r, x); b = max(b, y) } }
    return r < l ? nil : CGRect(x: l * 2, y: t * 2, width: (r - l + 1) * 2, height: (b - t + 1) * 2)
}
final class Taker: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let lock = NSLock(); private var events: [Event] = []
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        let all = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        let status = all?.first?[.status] as? Int ?? -1
        let e = Event(at: now(), status: status, box: b.imageBuffer.flatMap { box($0) })
        lock.lock(); events.append(e); lock.unlock()
    }
    func stream(_ s: SCStream, didStopWithError e: any Error) { print("  stopped:", e) }
    func all() -> [Event] { lock.lock(); defer { lock.unlock() }; return events }
}
func bounds(_ id: CGWindowID) -> CGRect? {
    let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
    return (list?.first?[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
}
func nap(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
func near(_ a: CGRect?, _ w: Double, _ h: Double) -> Bool { a.map { abs($0.width - w) < 14 && abs($0.height - h) < 14 && $0.minX < 14 && $0.minY < 14 } ?? false }
let hogging = NSLock(); var hogs = 0
func setHogs(_ n: Int) {
    hogging.lock(); hogs = n; hogging.unlock()
    for i in 0..<n { Thread.detachNewThread { var x = 1.0; while true { for _ in 0..<200_000 { x = (x * 1.0000001).truncatingRemainder(dividingBy: 7) + 1 }; hogging.lock(); let go = i < hogs; hogging.unlock(); if !go { return } } } }
}

@MainActor func round(_ n: Int, _ wide: Bool, _ busyMain: Bool) async throws -> Double? {
    let screen = NSScreen.screens[0].frame
    let w = NSWindow(contentRect: NSRect(x: screen.midX - 160, y: screen.midY - 160, width: 320, height: 320), styleMask: .borderless, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1); w.level = .screenSaver
    w.orderFrontRegardless(); w.display(); CATransaction.flush()
    defer { w.orderOut(nil); w.close() }
    let id = CGWindowID(w.windowNumber)
    var found: SCWindow?
    while found == nil { found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows.first { $0.windowID == id }; await nap(20) }
    let s = SCStreamConfiguration()
    let scale = NSScreen.screens[0].backingScaleFactor
    let side = Int(320 * scale)
    s.width = side; s.height = side; s.scalesToFit = true; s.minimumFrameInterval = CMTime(value: 1, timescale: 30); s.showsCursor = false
    s.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; s.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2; s.colorSpaceName = CGColorSpace.sRGB
    let taker = Taker()
    let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: found!), configuration: s, delegate: taker)
    try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker", qos: .userInteractive))
    try await stream.startCapture()
    for _ in 0..<1000 where !taker.all().contains(where: { near($0.box, Double(side), Double(side)) }) { await nap(10) }
    await nap(Int.random(in: 0...700))
    let asked = now()
    var f = w.frame
    if wide { f.origin.x -= f.width / 2; f.size.width *= 2 } else { f.origin.y -= f.height / 2; f.size.height *= 2 }
    w.setFrame(f, display: true); CATransaction.flush()
    if busyMain { let until = now() + 700; while now() < until {} }
    let goal = wide ? (Double(side), Double(side) / 2) : (Double(side) / 2, Double(side))
    var server: Double?, came: Double?
    for _ in 0..<1500 where came == nil {
        if server == nil, let b = bounds(id), b.width == f.width, b.height == f.height { server = now() - asked }
        came = taker.all().first { $0.at > asked && near($0.box, goal.0, goal.1) }.map { $0.at - asked }
        await nap(10)
    }
    let after = taker.all().filter { $0.at > asked - 100 }
    if came == nil || came! > 400 {
        print("  round \(n) wide \(wide): picture \(came.map { "\(Int($0)) ms" } ?? "NEVER"), window server \(server.map { "\(Int($0)) ms" } ?? "never")")
        print("    " + after.prefix(40).map { "\(Int($0.at - asked)):\($0.status)\($0.box.map { ":\(Int($0.width))x\(Int($0.height))" } ?? "")" }.joined(separator: " "))
    }
    // Pictures between the old size and the new one.
    let odd = after.filter { $0.at > asked && $0.box != nil && !near($0.box, goal.0, goal.1) && !near($0.box, Double(side), Double(side)) }
    if !odd.isEmpty { print("  round \(n): in between: \(odd.map { "\(Int($0.at - asked)) \($0.box!)" })") }
    if came == nil {
        w.backgroundColor = NSColor(srgbRed: 0.02, green: 1, blue: 0, alpha: 1); w.display(); CATransaction.flush(); await nap(3000)
        print("    after a change in the window: \(taker.all().last { $0.box != nil }?.box as Any)")
    }
    try? await stream.stopCapture()
    return came
}
@MainActor func run() async throws {
    let cores = ProcessInfo.processInfo.activeProcessorCount
    print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "cores", cores, "may record:", CGPreflightScreenCaptureAccess())
    for (name, threads, busyMain) in [("quiet", 0, false), ("busy", cores * 2, false), ("busy, main too", cores * 4, true)] {
        setHogs(threads)
        var times: [Double] = [], never = 0
        for n in 0..<30 { if let t = try await round(n, n % 2 == 0, busyMain) { times.append(t) } else { never += 1 } }
        times.sort()
        print("=== \(name): \(times.count) came, median \(Int(times[times.count / 2])) ms, slowest \(times.suffix(5).map { Int($0) }), never \(never)")
        setHogs(0); await nap(500)
    }
}
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in do { try await run() } catch { print("failed:", error); exit(1) }; exit(0) }
app.run()
