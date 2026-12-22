import AppKit
import CoreMedia
import ScreenCaptureKit

// Which ways bring a still window's picture when a stream starts without one.
struct Event { var at: Double; var status: Int; var hasImage: Bool }
let zero = DispatchTime.now().uptimeNanoseconds
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - zero) / 1e6 }
func nap(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }

final class Taker: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let lock = NSLock(); private var events: [Event] = []
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        let all = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        let e = Event(at: now(), status: all?.first?[.status] as? Int ?? -1, hasImage: b.imageBuffer != nil)
        lock.lock(); events.append(e); lock.unlock()
    }
    func stream(_ s: SCStream, didStopWithError e: any Error) { print("  stopped:", e) }
    func all() -> [Event] { lock.lock(); defer { lock.unlock() }; return events }
}
var hogs: [Process] = []
func setHogs(_ n: Int) {
    hogs.forEach { $0.terminate() }; hogs = []
    for _ in 0..<n {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); p.standardOutput = FileHandle(forWritingAtPath: "/dev/null"); try! p.run(); hogs.append(p)
    }
}
@MainActor func makeWindow(_ x: Double) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: x, y: 200, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1); w.title = "still"
    w.orderFrontRegardless(); w.display(); CATransaction.flush(); return w
}
func settings(_ f: SCContentFilter) -> SCStreamConfiguration {
    let s = SCStreamConfiguration(), k = Double(f.pointPixelScale)
    s.width = Int(f.contentRect.width * k) / 2 * 2; s.height = Int(f.contentRect.height * k) / 2 * 2
    s.minimumFrameInterval = CMTime(value: 1, timescale: 30); s.showsCursor = false; s.queueDepth = 6
    s.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange; s.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2; s.colorSpaceName = CGColorSpace.sRGB
    s.scalesToFit = true; s.preservesAspectRatio = true
    return s
}
func tellPicture(_ p: CVPixelBuffer) -> String {
    CVPixelBufferLockBaseAddress(p, .readOnly); defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
    let w = CVPixelBufferGetWidth(p), h = CVPixelBufferGetHeight(p)
    let y = CVPixelBufferGetBaseAddressOfPlane(p, 0)!.assumingMemoryBound(to: UInt8.self), c = CVPixelBufferGetBaseAddressOfPlane(p, 1)!.assumingMemoryBound(to: UInt8.self)
    let ry = CVPixelBufferGetBytesPerRowOfPlane(p, 0), rc = CVPixelBufferGetBytesPerRowOfPlane(p, 1)
    let at = (h / 4 * rc) + (w / 4) * 2
    return "\(w)x\(h) format \(CVPixelBufferGetPixelFormatType(p)) middle \(y[h / 2 * ry + w / 2]),\(c[at]),\(c[at + 1])"
}
var tally: [String: (yes: Int, no: Int, times: [Int])] = [:]
@MainActor func content() async throws -> SCShareableContent { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }

@MainActor func start(_ n: Int, _ kind: String, _ id: CGWindowID, _ lost: Int, change: @MainActor () -> Void) async throws -> Double? {
    let c = try await content()
    guard let window = c.windows.first(where: { $0.windowID == id }) else { print("  not listed"); return 0 }
    let display = c.displays.first { $0.displayID == CGMainDisplayID() }!
    let f = SCContentFilter(desktopIndependentWindow: window), s = settings(f), taker = Taker()
    let stream = SCStream(filter: f, configuration: s, delegate: taker)
    try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker", qos: .userInteractive))
    try await stream.startCapture()
    let started = now()
    func picture(_ since: Double, _ t: Taker) -> Event? { t.all().first { $0.at > since && $0.status == 0 && $0.hasImage } }
    var came: Double?
    for _ in 0..<150 where came == nil { came = picture(0, taker).map { $0.at - started }; if came == nil { await nap(10) } }
    if came == nil {
        let kinds = Dictionary(grouping: taker.all(), by: { "\($0.status)\($0.hasImage ? "i" : "-")" }).mapValues(\.count)
        print("  start \(n) (\(kind)): no picture in 1.5 s, frames by status \(kinds)")
        let t = now()
        for k in 0..<3 {
            let u = now()
            do {
                let shot = try await SCScreenshotManager.captureSampleBuffer(contentFilter: f, configuration: s)
                print("    screenshot \(k): \(Int(now() - u)) ms, \(shot.imageBuffer.map(tellPicture) ?? "no picture")")
            } catch { print("    screenshot \(k) failed", error) }
            await nap(400)
        }
        var back = picture(t, taker) != nil
        var e = tally["\(kind): 3 screenshots of the window"] ?? (0, 0, []); if back { e.yes += 1 } else { e.no += 1 }; tally["\(kind): 3 screenshots of the window"] = e
        print("    a picture in the stream after them: \(back)")
        let only = SCContentFilter(display: display, including: [window])
        let area = settings(only); area.width = s.width; area.height = s.height; area.sourceRect = window.frame
        let second = Taker()
        var extra: SCStream?
        let ways: [(String, () async throws -> Void)] = [
            ("screenshot of the display with only it", { _ = try await SCScreenshotManager.captureSampleBuffer(contentFilter: only, configuration: area) }),
            ("another background colour", { let c = settings(f); c.backgroundColor = CGColor(gray: 0.5, alpha: 1); try await stream.updateConfiguration(c) }),
            ("two pixels wider", { let c = settings(f); c.width += 2; try await stream.updateConfiguration(c) }),
            ("two pixels wider and back", { let c = settings(f); c.width += 2; try await stream.updateConfiguration(c); try await stream.updateConfiguration(settings(f)) }),
            ("a new filter for it", { try await stream.updateContentFilter(SCContentFilter(desktopIndependentWindow: window)) }),
            ("the display's filter and back", { try await stream.updateContentFilter(only); try await stream.updateContentFilter(f) }),
            ("a second stream", {
                let x = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: settings(f), delegate: second)
                try x.addStreamOutput(second, type: .screen, sampleHandlerQueue: DispatchQueue(label: "second", qos: .userInteractive))
                try await x.startCapture(); extra = x
            }),
            ("stop and start the stream", { try await stream.stopCapture(); try await stream.startCapture() }),
        ]
        for k in 0..<ways.count where !back {
            let (name, act) = ways[(k + lost) % ways.count]
            let u = now()
            do { try await act() } catch { print("    \(name) failed", error) }
            var took: Double?
            for _ in 0..<100 where took == nil { took = picture(u, taker).map { $0.at - u }; if took == nil { await nap(10) } }
            let key = "\(kind): \(name)"
            var entry = tally[key] ?? (0, 0, [])
            if let took { entry.yes += 1; entry.times.append(Int(took)); back = true } else { entry.no += 1 }
            tally[key] = entry
            print("    \(name): \(took.map { "\(Int($0)) ms" } ?? "no")")
            if let x = extra { print("      the second stream's own picture: \(picture(u, second) != nil)"); try? await x.stopCapture(); extra = nil }
        }
        if !back {
            let u = now(); change(); await nap(1000)
            print("    a change in the window: \(picture(u, taker).map { "\(Int($0.at - u)) ms" } ?? "no")")
        }
    }
    try? await stream.stopCapture()
    return came
}

@MainActor func run() async throws {
    print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "may record:", CGPreflightScreenCaptureAccess())
    let own = makeWindow(100)
    let child = Process(), out = Pipe(), into = Pipe()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["window"]
    child.standardOutput = out; child.standardInput = into; try child.run()
    defer { child.terminate() }
    let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let other = CGWindowID(line) ?? 0
    print("own window \(own.windowNumber), another app's window \(other)")
    await nap(3000)
    setHogs(24); await nap(1000)
    let begun = now()
    var shade = 0.0
    var (times, lost): ([String: [Double]], [String: Int]) = ([:], [:])
    var n = 0
    while now() - begun < 600_000, lost.values.reduce(0, +) < 40 {
        let kind = n.isMultiple(of: 2) ? "own" : "other"
        let isOwn = kind == "own"
        let id = isOwn ? CGWindowID(own.windowNumber) : other
        let t = try await start(n, kind, id, lost[kind, default: 0]) {
            if isOwn {
                shade = shade == 0 ? 0.3 : 0; own.backgroundColor = NSColor(srgbRed: shade, green: 1, blue: 0, alpha: 1); own.display(); CATransaction.flush()
            } else { into.fileHandleForWriting.write(Data("x\n".utf8)) }
        }
        if let t { times[kind, default: []].append(t) } else { lost[kind, default: 0] += 1 }
        n += 1
    }
    for kind in ["own", "other"] {
        let t = (times[kind] ?? []).sorted()
        print("=== \(kind) window: \(t.count) came, median \(t.isEmpty ? -1 : Int(t[t.count / 2])) ms, slowest \(t.suffix(6).map { Int($0) }), lost \(lost[kind] ?? 0)")
    }
    for (name, e) in tally.sorted(by: { $0.key < $1.key }) { print("=== \(name): brought it \(e.yes) of \(e.yes + e.no), ms \(e.times)") }
}
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.dropFirst().first == "window" {
    Task { @MainActor in
        let w = makeWindow(700); print(w.windowNumber)
        FileHandle.standardInput.readabilityHandler = { h in
            if h.availableData.isEmpty { exit(0) }
            Task { @MainActor in w.backgroundColor = NSColor(srgbRed: Double.random(in: 0...0.5), green: 1, blue: 0, alpha: 1); w.display(); CATransaction.flush() }
        }
    }
} else {
    Task { @MainActor in do { try await run() } catch { print("failed:", error); setHogs(0); exit(1) }; setHogs(0); exit(0) }
}
app.run()
