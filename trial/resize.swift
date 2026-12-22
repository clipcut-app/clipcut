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
    func trim() { lock.lock(); if events.count > 400 { events.removeFirst(events.count - 10) }; lock.unlock() }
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

func plane(_ p: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    var out: [UInt8] = []
    for k in 0..<CVPixelBufferGetPlaneCount(p) { let b = CVPixelBufferGetBaseAddressOfPlane(p, k)!, r = CVPixelBufferGetBytesPerRowOfPlane(p, k), w = CVPixelBufferGetWidthOfPlane(p, k) * (k + 1)
        for y in 0..<CVPixelBufferGetHeightOfPlane(p, k) { out.append(contentsOf: UnsafeRawBufferPointer(start: b + y * r, count: w)) } }
    return out
}
func settings() -> SCStreamConfiguration {
    let s = SCStreamConfiguration()
    s.width = 400; s.height = 300; s.sourceRect = CGRect(x: 100, y: 300, width: 400, height: 300)
    s.minimumFrameInterval = CMTime(value: 1, timescale: 30); s.showsCursor = false; s.queueDepth = 6
    s.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; s.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2; s.colorSpaceName = CGColorSpace.sRGB
    return s
}
@MainActor func filter() async throws -> SCContentFilter {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    let own = content.applications.filter { $0.processID == getpid() }
    return SCContentFilter(display: content.displays.first { $0.displayID == CGMainDisplayID() }!, excludingApplications: own, exceptingWindows: [])
}
@MainActor func flash(_ x: Double, _ top: Double) {
    let w = NSWindow(contentRect: NSRect(x: x, y: NSScreen.screens[0].frame.height - top, width: 20, height: 20), styleMask: .borderless, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.level = .screenSaver; w.orderFrontRegardless(); w.display(); CATransaction.flush(); w.close()
}
var tally: [String: (yes: Int, no: Int, times: [Int])] = [:]
/// Starts a recording of an area of the still display. With no picture in 1.5 s, tries the ways to get one, in an order that rotates.
@MainActor func start(_ n: Int, _ lost: Int) async throws -> Double? {
    let f = try await filter(), s = settings(), taker = Taker()
    let stream = SCStream(filter: f, configuration: s, delegate: taker)
    try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker", qos: .userInteractive))
    try await stream.startCapture()
    let started = now()
    func picture(_ since: Double) -> Event? { taker.all().first { $0.at > since && $0.status == 0 && $0.hasImage } }
    var came: Double?
    for _ in 0..<150 where came == nil { came = picture(0).map { $0.at - started }; if came == nil { await nap(10) } }
    if came == nil {
        let kinds = Dictionary(grouping: taker.all(), by: { "\($0.status)\($0.hasImage ? "i" : "-")" }).mapValues(\.count)
        print("  start \(n): no picture in 1.5 s, frames by status \(kinds)")
        // A picture by itself does not end the loss, so this can come before the others.
        let t = now()
        do {
            let shot = try await SCScreenshotManager.captureSampleBuffer(contentFilter: f, configuration: s)
            if let p = shot.imageBuffer {
                print("    screenshot: \(Int(now() - t)) ms, \(CVPixelBufferGetWidth(p))x\(CVPixelBufferGetHeight(p)) format \(CVPixelBufferGetPixelFormatType(p)) curve \(CVBufferCopyAttachment(p, kCVImageBufferTransferFunctionKey, nil) as Any? ?? "none"), luma \(plane(p).prefix(120_000).reduce(0) { $0 + Int($1) } / 120_000)")
                shots.append(plane(p))
            } else { print("    screenshot: no picture") }
        } catch { print("    screenshot failed", error) }
        await nap(300)
        print("    a picture in the stream after the screenshot: \(picture(t) != nil)")
        let ways: [(String, () async throws -> Void)] = [
            ("29.9 frames a second", { let c = settings(); c.minimumFrameInterval = CMTime(value: 100, timescale: 2990); try await stream.updateConfiguration(c) }),
            ("area half a point over", { let c = settings(); c.sourceRect = CGRect(x: 100.5, y: 300, width: 400, height: 300); try await stream.updateConfiguration(c) }),
            ("with the pointer", { let c = settings(); c.showsCursor = true; try await stream.updateConfiguration(c) }),
            ("another background colour", { let c = settings(); c.backgroundColor = CGColor(gray: 0.5, alpha: 1); try await stream.updateConfiguration(c) }),
            ("a window outside the area", { flash(900, 100) }),
            ("stop and start the stream", { try await stream.stopCapture(); try await stream.startCapture() }),
            ("a window in the area", { flash(250, 450) }),
        ]
        for k in 0..<ways.count {
            let (name, act) = ways[(k + lost) % ways.count]
            if picture(t) != nil { break }
            let u = now()
            do { try await act() } catch { print("    \(name) failed", error) }
            var back: Double?
            for _ in 0..<100 where back == nil { back = picture(u).map { $0.at - u }; if back == nil { await nap(10) } }
            var entry = tally[name] ?? (0, 0, [])
            if let back { entry.yes += 1; entry.times.append(Int(back)) } else { entry.no += 1 }
            tally[name] = entry
            print("    \(name): \(back.map { "\(Int($0)) ms" } ?? "no")")
        }
    }
    try? await stream.stopCapture()
    return came
}
var shots: [[UInt8]] = []
/// Changes a filmed window's size or colour many times in one recording, and counts the changes never shown within 1.5 s.
@MainActor func changes(_ tries: Int, until: Double) async throws {
    let screen = NSScreen.screens[0].frame
    let w = NSWindow(contentRect: NSRect(x: screen.midX - 160, y: screen.midY - 160, width: 320, height: 320), styleMask: .borderless, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1); w.level = .screenSaver
    w.orderFrontRegardless(); w.display(); CATransaction.flush()
    defer { w.orderOut(nil); w.close() }
    let id = CGWindowID(w.windowNumber); let listed = now(); var found: SCWindow?
    while found == nil, now() - listed < 20_000 { found = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows.first { $0.windowID == id }; await nap(20) }
    guard let found else { print("  the window was never listed"); return }
    let s = settings(); let side = Int(320 * NSScreen.screens[0].backingScaleFactor)
    s.sourceRect = .zero; s.width = side; s.height = side; s.scalesToFit = true
    let f = SCContentFilter(desktopIndependentWindow: found), taker = Taker()
    let stream = SCStream(filter: f, configuration: s, delegate: taker)
    try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker", qos: .userInteractive))
    try await stream.startCapture()
    await nap(1500)
    var times: [Double] = [], lost = 0
    let full = Double(side)
    for n in 0..<tries where now() < until {
        let step = n % 4   // wide, square, tall, square
        var fr = NSRect(x: screen.midX - 160, y: screen.midY - 160, width: 320, height: 320)
        if step == 0 { fr.origin.x -= 160; fr.size.width = 640 }; if step == 2 { fr.origin.y -= 160; fr.size.height = 640 }
        let goal = step == 0 ? (full, full / 2) : step == 2 ? (full / 2, full) : (full, full)
        let asked = now(); taker.trim()
        w.setFrame(fr, display: true); CATransaction.flush()
        var came: Double?
        for _ in 0..<150 where came == nil { came = taker.all().last { $0.at > asked && near($0.box, goal.0, goal.1) }.map { $0.at - asked }; if came == nil { await nap(10) } }
        if let came { times.append(came) } else {
            lost += 1
            let ev = taker.all().filter { $0.at > asked }
            print("  change \(n) (step \(step)): not shown in 1.5 s, window server says \(bounds(id).map { "\(Int($0.width))x\(Int($0.height))" } ?? "none")"); tell(ev, from: asked)
            let t = now()
            if let p = try? await SCScreenshotManager.captureSampleBuffer(contentFilter: f, configuration: s).imageBuffer { print("    screenshot \(Int(now() - t)) ms: \(box(p).map { "\($0)" } ?? "no green"), right: \(near(box(p), goal.0, goal.1))") }
        }
        await nap(Int.random(in: 0...120))
    }
    try? await stream.stopCapture()
    times.sort()
    print("=== changes: \(times.count) shown, median \(times.isEmpty ? -1 : Int(times[times.count / 2])) ms, slowest \(times.suffix(8).map { Int($0) }), lost \(lost)")
}
@MainActor func run() async throws {
    print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "may record:", CGPreflightScreenCaptureAccess())
    let keeper = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 24, height: 24), styleMask: .borderless, backing: .buffered, defer: false)
    keeper.isReleasedWhenClosed = false; keeper.orderFrontRegardless(); keeper.display(); CATransaction.flush(); await nap(1000)
    setHogs(24); await nap(1000)
    let begun = now()
    var times: [Double] = [], lost = 0
    for n in 0..<1500 where now() - begun < 480_000 && lost < 30 { if let t = try await start(n, lost) { times.append(t) } else { lost += 1 } }
    times.sort()
    print("=== starts: \(times.count) came, median \(times.isEmpty ? -1 : Int(times[times.count / 2])) ms, slowest \(times.suffix(8).map { Int($0) }), lost \(lost)")
    for (name, e) in tally.sorted(by: { $0.key < $1.key }) { print("=== \(name): brought it back \(e.yes) of \(e.yes + e.no), ms \(e.times)") }
    if let one = shots.first { print("=== screenshots that differ from the first: \(shots.filter { zip($0, one).contains { abs(Int($0) - Int($1)) > 2 } }.count) of \(shots.count)") }
    try await changes(4000, until: now() + 420_000)
    setHogs(0)
}
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in do { try await run() } catch { print("failed:", error); setHogs(0); exit(1) }; setHogs(0); exit(0) }
app.run()
