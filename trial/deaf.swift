import AppKit

// Does a global event monitor still hear clicks and scrolls over a window whose app is too busy to take them?
let zero = DispatchTime.now().uptimeNanoseconds
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds - zero) / 1e6 }
func makeWindow(_ x: Double) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: x, y: 300, width: 80, height: 80), styleMask: .borderless, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false; w.backgroundColor = .gray; w.level = .screenSaver
    w.orderFrontRegardless(); w.display(); CATransaction.flush(); return w
}
setbuf(stdout, nil)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.count > 1 {
    let w = makeWindow(300); print(w.windowNumber)
    // "b <ms>" keeps the main thread busy that long.
    Thread.detachNewThread {
        while let line = readLine() {
            let ms = Double(line.dropFirst(2)) ?? 0
            DispatchQueue.main.async { Thread.sleep(forTimeInterval: ms / 1000) }
        }
        exit(0)
    }
    app.run()
}
print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "may post:", CGPreflightPostEventAccess())
let child = Process(), out = Pipe(), into = Pipe()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["window"]
child.standardOutput = out; child.standardInput = into; try! child.run()
_ = out.fileHandleForReading.availableData
var hogs: [Process] = []
let lock = NSLock(); var heard: [(type: UInt, at: Double, stamp: Double)] = []
let token = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .scrollWheel]) { e in
    lock.lock(); heard.append((e.type.rawValue, now(), e.timestamp * 1000 - Double(zero) / 1e6)); lock.unlock()
}
func post(_ p: CGPoint, _ held: Double) {
    func mouse(_ t: CGEventType) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
    mouse(.mouseMoved); Thread.sleep(forTimeInterval: 0.06)
    mouse(.leftMouseDown); if held > 0 { Thread.sleep(forTimeInterval: held) }; mouse(.leftMouseUp)
    Thread.sleep(forTimeInterval: 0.2)
}
let top = NSScreen.screens[0].frame.height
Thread.detachNewThread {
    Thread.sleep(forTimeInterval: 1.5)
    let p = CGPoint(x: 340, y: top - 340)
    // Name, how long the other app is busy, whether it becomes busy only after the held click, busy processes.
    let kinds: [(String, Int, Bool, Int)] = [("free", 0, false, 0), ("busy 3 s", 3000, false, 0), ("busy 15 s", 15000, false, 0), ("busy 15 s after the first click", 15000, true, 0), ("free, loaded Mac", 0, false, 24), ("busy 3 s, loaded Mac", 3000, false, 24)]
    for (name, busy, late, load) in kinds {
        for _ in 0..<load { let q = Process(); q.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); q.standardOutput = FileHandle(forWritingAtPath: "/dev/null"); try! q.run(); hogs.append(q) }
        for round in 0..<(busy > 5000 ? 3 : 15) {
            lock.lock(); heard = []; lock.unlock()
            func block() { if busy > 0 { into.fileHandleForWriting.write(Data("b \(busy)\n".utf8)); Thread.sleep(forTimeInterval: 0.1) } }
            if !late { block() }
            let begun = now()
            post(p, 0.06)
            if late { block() }
            post(p, 0)
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -7, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            let end = now() + 10_000
            func count() -> Int { lock.lock(); defer { lock.unlock() }; return heard.count }
            while count() < 5, now() < end { Thread.sleep(forTimeInterval: 0.01) }
            let inTime = count()
            if busy > 0 { while count() < 5, now() < begun + Double(busy) + 4000 { Thread.sleep(forTimeInterval: 0.01) } }
            Thread.sleep(forTimeInterval: 0.3)
            lock.lock(); let h = heard; lock.unlock()
            print("\(name) \(round): \(inTime) of 5 heard within 10 s, \(h.count) in the end: " + h.map { "\($0.type)@\(Int($0.at - begun))(\(Int($0.stamp - begun)))" }.joined(separator: " "))
            if busy > 0 { Thread.sleep(forTimeInterval: max(0, (begun + Double(busy) + 500 - now()) / 1000)) }
        }
        hogs.forEach { $0.terminate() }; hogs = []
    }
    child.terminate(); exit(0)
}
app.run()
