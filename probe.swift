// Which stage leaves frames out on a display that isn't 60 Hz (#404), and which rate gives even steps?
//
//   swiftc -O -swift-version 5 probe.swift -o probe && ./probe [display number, from 0] [seconds]
//
// Opens a small window of its own on the display, changes its picture 60 times a second for one half and at
// every refresh for the other, and films that display with several streams at once, one per rate limit.
// Prints counts and gaps only. Keeps no picture and writes no file. Needs Screen Recording for the terminal.
import AppKit
import CoreMedia
import QuartzCore
import ScreenCaptureKit

struct Limit { let name: String; let interval: CMTime; let depth: Int; let hold: Int }

final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
    let hold: Int
    var held: [CMSampleBuffer] = []
    var times: [Double] = []
    var idle = 0
    init(hold: Int) { self.hold = hold }
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let all = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let raw = all.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { return }
        if status == .idle { idle += 1 }
        guard status == .complete else { return }
        times.append(buffer.presentationTimeStamp.seconds)
        // As the recorder does: the newest pictures stay out until later ones replace them.
        held.append(buffer)
        if held.count > hold { held.removeFirst() }
    }
}

final class Picture: NSView {
    var rate = 0.0  // 0: every refresh
    var start = 0.0
    var last = -1
    var changes: [Double] = []
    var link: CADisplayLink?
    let bar = CALayer()
    func begin() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        bar.backgroundColor = NSColor.white.cgColor
        layer?.addSublayer(bar)
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }
    @objc func tick(_ link: CADisplayLink) {
        let time = link.targetTimestamp
        // A 60 fps video on this display: its newest frame at each refresh.
        let step = rate == 0 ? last + 1 : Int(((time - start) * rate).rounded(.down))
        guard step != last else { return }
        last = step
        changes.append(time)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bar.frame = CGRect(x: CGFloat(step * 7 % 380), y: 0, width: 20, height: bounds.height)
        CATransaction.commit()
    }
}

func gaps(_ times: [Double], refresh: Double) -> String {
    var counts: [Int: Int] = [:]
    for (a, b) in zip(times, times.dropFirst()) { counts[Int(((b - a) * refresh).rounded()), default: 0] += 1 }
    return counts.keys.sorted().map { "\($0)r:\(counts[$0]!)" }.joined(separator: " ")
}

@MainActor func run() async throws {
    let arguments = CommandLine.arguments
    let number = arguments.count > 1 ? Int(arguments[1]) ?? 0 : 0
    let seconds = arguments.count > 2 ? Double(arguments[2]) ?? 10 : 10
    let screens = NSScreen.screens
    guard screens.indices.contains(number) else { return print("displays: 0 to \(screens.count - 1)") }
    let screen = screens[number]
    let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID
    let refresh = Double(screen.maximumFramesPerSecond)
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    guard let display = content.displays.first(where: { $0.displayID == id }) else { return print("no such display") }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let scale = Double(filter.pointPixelScale)
    print("display \(number): \(display.width)x\(display.height) at \(refresh) Hz, scale \(scale)")

    let window = NSWindow(
        contentRect: NSRect(x: screen.frame.midX - 200, y: screen.frame.midY - 100, width: 400, height: 200),
        styleMask: .borderless, backing: .buffered, defer: false)
    let picture = Picture(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
    window.contentView = picture
    window.level = .floating
    window.orderFrontRegardless()
    picture.begin()

    let every = max(1, (refresh / 60).rounded())
    let limits = [
        Limit(name: "60, as now", interval: CMTime(value: 1, timescale: 60), depth: 6, hold: 4),
        Limit(name: "60, nothing held", interval: CMTime(value: 1, timescale: 60), depth: 6, hold: 0),
        Limit(name: "61", interval: CMTime(value: 1, timescale: 61), depth: 6, hold: 0),
        Limit(name: "\(refresh / every)", interval: CMTime(value: CMTimeValue(every), timescale: CMTimeScale(refresh)), depth: 6, hold: 0),
        Limit(name: "\(refresh)", interval: CMTime(value: 1, timescale: CMTimeScale(refresh)), depth: 6, hold: 0),
        Limit(name: "\(refresh), held", interval: CMTime(value: 1, timescale: CMTimeScale(refresh)), depth: 6, hold: 4),
        Limit(name: "no limit", interval: .zero, depth: 6, hold: 0),
    ]
    for rate in [60.0, 0] {
        print(rate == 0 ? "\nchanges at every refresh" : "\nchanges 60 times a second")
        // One at a time, so the streams don't slow each other.
        for limit in limits {
            let settings = SCStreamConfiguration()
            settings.width = Int(Double(display.width) * scale) & ~1
            settings.height = Int(Double(display.height) * scale) & ~1
            settings.minimumFrameInterval = limit.interval
            settings.queueDepth = limit.depth
            settings.showsCursor = false
            settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            let output = Output(hold: limit.hold)
            let stream = SCStream(filter: filter, configuration: settings, delegate: nil)
            let queue = DispatchQueue(label: "probe", qos: .userInteractive)
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
            picture.rate = rate
            picture.start = CACurrentMediaTime()
            picture.last = -1
            try await stream.startCapture()
            try await Task.sleep(for: .seconds(1))
            picture.changes = []
            queue.sync { output.times = []; output.idle = 0 }
            try await Task.sleep(for: .seconds(seconds))
            let changes = picture.changes
            let (times, idle) = queue.sync { (output.times, output.idle) }
            try await stream.stopCapture()
            print(
                "limit \(limit.name): \(changes.count) changes [\(gaps(changes, refresh: refresh))], "
                    + "\(times.count) frames [\(gaps(times, refresh: refresh))], \(idle) idle")
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await run() } catch { print("failed: \((error as NSError).domain) \((error as NSError).code)") }
    exit(0)
}
app.run()
