import AppKit
// "count": reads how often the left button was pressed. "tap": asks for an event tap, which needs a permission.
let mode = CommandLine.arguments[1]
let out = CommandLine.arguments[2]
var lines = ["\(mode): listen access \(CGPreflightListenEventAccess()), post access \(CGPreflightPostEventAccess()), trusted \(AXIsProcessTrusted())"]
if mode == "tap" {
    let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: 1 << CGEventType.leftMouseDown.rawValue, callback: { _, _, e, _ in .passUnretained(e) }, userInfo: nil)
    lines.append("tap made: \(tap != nil)")
}
let end = Date.now + 6
var last: UInt32? = nil
while Date.now < end {
    if mode == "count" {
        let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        if count != last { lines.append("left presses \(count)"); last = count }
    }
    RunLoop.main.run(until: .now + 0.005)
}
try! (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
