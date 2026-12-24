import AppKit

// Repeats the posted clicks and scroll of the test in a new process each time, beside the test
// run, and looks closer when the global monitor misses something.
let zero = DispatchTime.now().uptimeNanoseconds
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - zero) / 1e6 }
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
func makeWindow(_ x: Double) -> NSWindow {
    let w = NSWindow(
        contentRect: NSRect(x: x, y: NSScreen.screens[0].frame.midY, width: 80, height: 80), styleMask: .borderless,
        backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.backgroundColor = .gray; w.level = .screenSaver
    w.orderFrontRegardless(); w.display(); CATransaction.flush(); return w
}
let role = CommandLine.arguments[1]
if role == "window" {
    let w = makeWindow(160); print(w.windowNumber)
    Thread.detachNewThread { while readLine() != nil {}; exit(0) }
    app.run()
}
if role == "loop" {
    let end = Date() + Double(CommandLine.arguments[2])!
    let me = CommandLine.arguments[0]
    var rounds = 0
    while Date() < end {
        rounds += 1
        let other = Process(), out = Pipe(), into = Pipe()
        other.executableURL = URL(fileURLWithPath: me); other.arguments = ["window"]
        other.standardOutput = out; other.standardInput = into; try! other.run()
        _ = out.fileHandleForReading.availableData
        let p = Process(); p.executableURL = URL(fileURLWithPath: me); p.arguments = ["round", "\(rounds)"]
        try! p.run()
        let limit = Date() + 60
        while p.isRunning, Date() < limit { Thread.sleep(forTimeInterval: 0.02) }
        if p.isRunning { print("round \(rounds): killed"); kill(p.processIdentifier, SIGKILL) }
        other.terminate(); other.waitUntilExit()
    }
    print("\(rounds) rounds"); exit(0)
}
let round = CommandLine.arguments[2]
let own = makeWindow(40)
let lock = NSLock()
nonisolated(unsafe) var heard: [(who: String, type: UInt, at: Double)] = []
let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .scrollWheel]
func note(_ who: String, _ e: NSEvent) { lock.lock(); heard.append((who, e.type.rawValue, now())); lock.unlock() }
func add(_ who: String) -> Any { NSEvent.addGlobalMonitorForEvents(matching: mask) { note(who, $0) }! }
nonisolated(unsafe) var a: Any? = add("A")
let local = NSEvent.addLocalMonitorForEvents(matching: mask) { note("own", $0); return $0 }
nonisolated(unsafe) var active: [String] = []
for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
    NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
        lock.lock(); active.append("\(name.rawValue.dropFirst(13))@\(Int(now()))"); lock.unlock()
    }
}
func count(_ t: CGEventType) -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: t) }
func counts() -> String { "\(count(.leftMouseDown)) downs \(count(.leftMouseUp)) ups \(count(.scrollWheel)) scrolls" }
func scroll() {
    CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -7, wheel2: 0, wheel3: 0)?
        .post(tap: .cghidEventTap)
}
func click(_ p: CGPoint, _ held: Double) {
    func mouse(_ t: CGEventType) {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    mouse(.mouseMoved); Thread.sleep(forTimeInterval: 0.06)
    mouse(.leftMouseDown); if held > 0 { Thread.sleep(forTimeInterval: held) }; mouse(.leftMouseUp)
    Thread.sleep(forTimeInterval: 0.2)
}
func take() -> [(who: String, type: UInt, at: Double)] { lock.lock(); defer { heard = []; lock.unlock() }; return heard }
func have() -> Int { lock.lock(); defer { lock.unlock() }; return heard.count }
func text(_ h: [(who: String, type: UInt, at: Double)]) -> String {
    h.map { "\($0.who):\([1: "down", 2: "up", 22: "scroll"][$0.type] ?? "?")@\(Int($0.at))" }.joined(separator: " ")
}
func windows(at p: CGPoint) -> String {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter {
        guard let b = $0[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: b as! CFDictionary) else { return false }
        return r.contains(p)
    }.map { "\($0[kCGWindowOwnerName as String] ?? "?")(\($0[kCGWindowOwnerPID as String] ?? 0)) layer \($0[kCGWindowLayer as String] ?? 0)" }
        .joined(separator: ", ")
}
func state(_ p: CGPoint) -> String {
    let front = NSWorkspace.shared.frontmostApplication
    let at = CGEvent(source: nil)!.location
    return "front \(front?.localizedName ?? "none")(\(front?.processIdentifier ?? 0)), me \(getpid()) active \(DispatchQueue.main.sync { NSApp.isActive }), "
        + "pointer \(Int(at.x)),\(Int(at.y)), windows there: \(windows(at: p)); \(counts())"
}
let y = NSScreen.screens[0].frame.height - own.frame.midY
Thread.detachNewThread {
    Thread.sleep(forTimeInterval: 0.3)
    for (place, point) in [("own", CGPoint(x: 80, y: y)), ("beside", CGPoint(x: 200, y: y))] {
        _ = take()
        let before = counts(), begun = now()
        click(point, 0.06); click(point, 0); scroll()
        let end = now() + 3_000
        while have() < 5, now() < end { Thread.sleep(forTimeInterval: 0.01) }
        guard have() < 5 else { continue }
        print("round \(round) \(place): \(have()) of 5, begun \(Int(begun)), \(text(take())); counts were \(before); active \(active)")
        print("   now \(state(point))")
        for i in 0..<5 { scroll(); Thread.sleep(forTimeInterval: 0.2); if i == 4 { Thread.sleep(forTimeInterval: 0.5) } }
        print("   5 more scrolls: \(text(take()))")
        click(point, 0.06); click(point, 0); Thread.sleep(forTimeInterval: 0.5)
        print("   2 more clicks: \(text(take()))")
        nonisolated(unsafe) var b: Any?
        DispatchQueue.main.sync { b = add("B") }
        Thread.sleep(forTimeInterval: 0.3)
        for _ in 0..<3 { scroll(); Thread.sleep(forTimeInterval: 0.2) }; Thread.sleep(forTimeInterval: 0.5)
        print("   with a second monitor, 3 scrolls: \(text(take()))")
        DispatchQueue.main.sync { NSEvent.removeMonitor(a!); NSEvent.removeMonitor(b!); a = add("C") }
        Thread.sleep(forTimeInterval: 0.3)
        for _ in 0..<3 { scroll(); Thread.sleep(forTimeInterval: 0.2) }; Thread.sleep(forTimeInterval: 0.5)
        print("   both replaced, 3 scrolls: \(text(take()))")
        Thread.sleep(forTimeInterval: 5)
        for _ in 0..<3 { scroll(); Thread.sleep(forTimeInterval: 0.2) }; Thread.sleep(forTimeInterval: 0.5)
        print("   5 s later, 3 scrolls: \(text(take())); \(state(point))")
    }
    exit(0)
}
app.run()
