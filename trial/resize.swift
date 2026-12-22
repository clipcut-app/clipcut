import AppKit
import CoreMedia
import ScreenCaptureKit

struct Event { var at: Double; var status: Int; var box: CGRect?; var hasImage: Bool; var shown: Double; var keys: String }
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
        let info = all?.first ?? [:]
        let status = info[.status] as? Int ?? -1
        let e = Event(at: now(), status: status, box: b.imageBuffer.flatMap { box($0) }, hasImage: b.imageBuffer != nil,
            shown: Double(CMTimeConvertScale(b.presentationTimeStamp, timescale: 1_000_000, method: .default).value) / 1000 - Double(zero) / 1e6,
            keys: info.keys.filter { $0 != .status && $0 != .displayTime }.map { "\($0.rawValue.replacingOccurrences(of: "SCStreamUpdateFrame", with: ""))=\(info[$0]!)" }.sorted().joined(separator: ",").replacingOccurrences(of: "\n", with: " "))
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
var hogs: [Process] = []
func setHogs(_ n: Int) {
    hogs.forEach { $0.terminate() }; hogs = []
    for _ in 0..<n {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); p.standardOutput = FileHandle(forWritingAtPath: "/dev/null"); try! p.run(); hogs.append(p)
    }
}
func tell(_ events: [Event], from asked: Double) {
    print("    status:image:box at ms (shown at): " + events.prefix(30).map { "\(Int($0.at - asked)):\($0.status)\($0.hasImage ? "i" : "-")\($0.box.map { "\(Int($0.width))x\(Int($0.height))" } ?? "")(\(Int($0.shown - asked)))" }.joined(separator: " ") + " ... \(events.count) in all")
    for e in events.prefix(3) { print("      keys at \(Int(e.at - asked)): \(e.keys.prefix(700))") }
}
/// Tries, one after another, what might make the system send the picture.
@MainActor func rescue(_ stream: SCStream, _ taker: Taker, _ s: SCStreamConfiguration, _ filter: SCContentFilter, _ good: @escaping (Event) -> Bool, _ touch: () -> Void) async {
    func came(_ since: Double, _ ms: Int) async -> Double? {
        for _ in 0..<ms / 10 { if let e = taker.all().first(where: { $0.at > since && good($0) }) { return e.at - since }; await nap(10) }
        return nil
    }
    var t = now()
    do { try await stream.updateConfiguration(s) } catch { print("    update failed", error) }
    print("    same configuration again: \(await came(t, 4000).map { "\(Int($0)) ms" } ?? "no")")
    t = now()
    do { try await stream.updateContentFilter(filter) } catch { print("    filter failed", error) }
    print("    same filter again: \(await came(t, 4000).map { "\(Int($0)) ms" } ?? "no")")
    t = now(); touch()
    print("    a change on screen: \(await came(t, 4000).map { "\(Int($0)) ms" } ?? "no")")
}
@MainActor func round(_ n: Int, _ wide: Bool, _ busyMain: Bool) async throws -> Double? {
    let screen = NSScreen.screens[0].frame
    let w = NSWindow(contentRect: NSRect(x: screen.midX - 160, y: screen.midY - 160, width: 320, height: 320), styleMask: .borderless, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1); w.level = .screenSaver
    w.orderFrontRegardless(); w.display(); CATransaction.flush()
    defer { w.orderOut(nil); w.close() }
    let id = CGWindowID(w.windowNumber)
    var found: SCWindow?
    let listed = now()
    while found == nil { if now() - listed > 20_000 { print("  round \(n): the window was never listed"); return nil }; found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows.first { $0.windowID == id }; await nap(20) }
    let s = SCStreamConfiguration()
    let scale = NSScreen.screens[0].backingScaleFactor
    let side = Int(320 * scale)
    s.width = side; s.height = side; s.scalesToFit = true; s.minimumFrameInterval = CMTime(value: 1, timescale: 30); s.showsCursor = false
    s.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; s.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2; s.colorSpaceName = CGColorSpace.sRGB
    let taker = Taker()
    let filter = SCContentFilter(desktopIndependentWindow: found!)
    let stream = SCStream(filter: filter, configuration: s, delegate: taker)
    try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker", qos: .userInteractive))
    try await stream.startCapture()
    let begun = now()
    for _ in 0..<800 where !taker.all().contains(where: { near($0.box, Double(side), Double(side)) }) { await nap(10) }
    if !taker.all().contains(where: { near($0.box, Double(side), Double(side)) }) {
        print("  round \(n): NO FIRST picture of the window in 8 s"); tell(taker.all(), from: begun)
        await rescue(stream, taker, s, filter, { near($0.box, Double(side), Double(side)) }) { w.alphaValue = 0.99; w.display(); CATransaction.flush() }
        firstMissing += 1; try? await stream.stopCapture(); return nil
    }
    await nap(Int.random(in: 0...700))
    let asked = now()
    var f = w.frame
    if wide { f.origin.x -= f.width / 2; f.size.width *= 2 } else { f.origin.y -= f.height / 2; f.size.height *= 2 }
    w.setFrame(f, display: true); CATransaction.flush()
    if busyMain { let until = now() + 700; while now() < until {} }
    let goal = wide ? (Double(side), Double(side) / 2) : (Double(side) / 2, Double(side))
    var server: Double?, came: Double?
    for _ in 0..<800 where came == nil {
        if server == nil, let b = bounds(id), b.width == f.width, b.height == f.height { server = now() - asked }
        came = taker.all().first { $0.at > asked && near($0.box, goal.0, goal.1) }.map { $0.at - asked }
        await nap(10)
    }
    let after = taker.all().filter { $0.at > asked - 100 }
    if came == nil || came! > 400 {
        print("  round \(n) wide \(wide): picture \(came.map { "\(Int($0)) ms" } ?? "NEVER"), window server \(server.map { "\(Int($0)) ms" } ?? "never")")
tell(after, from: asked)
    }
    // Pictures between the old size and the new one.
    let odd = after.filter { $0.at > asked && $0.box != nil && !near($0.box, goal.0, goal.1) && !near($0.box, Double(side), Double(side)) }
    if !odd.isEmpty { print("  round \(n): in between: \(odd.map { "\(Int($0.at - asked)) \($0.box!)" })") }
    if came == nil {
        await rescue(stream, taker, s, filter, { near($0.box, goal.0, goal.1) }) { w.alphaValue = 0.99; w.display(); CATransaction.flush() }
    }
    try? await stream.stopCapture()
    return came
}
var firstMissing = 0
/// Starts a recording of an area of the still display and waits for its first picture.
@MainActor func start(_ n: Int, _ keeper: NSWindow) async throws -> Double? {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let display = content.displays.first { $0.displayID == CGMainDisplayID() }!
    let own = content.applications.filter { $0.processID == getpid() }
    let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
    let s = SCStreamConfiguration()
    s.width = 400; s.height = 300; s.sourceRect = CGRect(x: 100, y: 300, width: 400, height: 300)
    s.minimumFrameInterval = CMTime(value: 1, timescale: 30); s.showsCursor = false; s.queueDepth = 6
    s.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; s.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2; s.colorSpaceName = CGColorSpace.sRGB
    let taker = Taker()
    let stream = SCStream(filter: filter, configuration: s, delegate: taker)
    try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker", qos: .userInteractive))
    let asked = now()
    try await stream.startCapture()
    let started = now()
    var came: Double?
    for _ in 0..<800 where came == nil { came = taker.all().first { $0.status == 0 && $0.hasImage }.map { $0.at - started }; await nap(10) }
    if came == nil {
        print("  start \(n): NO picture in 8 s, startCapture took \(Int(started - asked)) ms"); tell(taker.all(), from: started)
        await rescue(stream, taker, s, filter, { $0.status == 0 && $0.hasImage }) {
            let w = NSWindow(contentRect: NSRect(x: 150, y: NSScreen.screens[0].frame.height - 500, width: 50, height: 50), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.orderFrontRegardless(); w.display(); CATransaction.flush(); w.close()
        }
    }
    try? await stream.stopCapture()
    return came
}
@MainActor func run() async throws {
    let cores = ProcessInfo.processInfo.activeProcessorCount
    print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "cores", cores, "may record:", CGPreflightScreenCaptureAccess())
    let keeper = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 24, height: 24), styleMask: .borderless, backing: .buffered, defer: false)
    keeper.isReleasedWhenClosed = false; keeper.orderFrontRegardless(); keeper.display(); CATransaction.flush(); await nap(1000)
    for (name, processes, tries) in [("quiet", 0, 15), ("24 busy processes", 24, 90)] {
        let until = now() + 600_000
        setHogs(processes); await nap(1000)
        var times: [Double] = [], never = 0
        for n in 0..<tries where now() < until - 300_000 { if let t = try await start(n, keeper) { times.append(t) } else { never += 1 } }
        times.sort()
        print("=== start, \(name): \(times.count) came, median \(times.isEmpty ? -1 : Int(times[times.count / 2])) ms, slowest \(times.suffix(5).map { Int($0) }), never \(never)")
        times = []; never = 0
        for n in 0..<tries where now() < until { if let t = try await round(n, n % 2 == 0, false) { times.append(t) } else { never += 1 } }
        times.sort()
        print("=== resize, \(name): \(times.count) came, median \(times.isEmpty ? -1 : Int(times[times.count / 2])) ms, slowest \(times.suffix(5).map { Int($0) }), never \(never) (\(firstMissing) without a first picture so far)")
        setHogs(0); await nap(500)
    }
}
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in do { try await run() } catch { print("failed:", error); setHogs(0); exit(1) }; setHogs(0); exit(0) }
app.run()
