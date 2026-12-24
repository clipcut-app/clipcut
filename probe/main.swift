import AppKit
import ApplicationServices

setvbuf(stdout, nil, _IOLBF, 0)
let start = ContinuousClock.now
func log(_ s: String) { print("PROBE", start.duration(to: .now), s) }

// Samples this process once each time the main thread has not answered for 2 s.
final class Watch: @unchecked Sendable {
    let lock = NSLock()
    var answered = Date()
    var count = 0
    func run() {
        Thread.detachNewThread { [self] in
            while true {
                DispatchQueue.main.async { self.lock.withLock { self.answered = Date() } }
                Thread.sleep(forTimeInterval: 1)
                let late = lock.withLock { Date().timeIntervalSince(answered) }
                if late > 3, count < 3 {
                    count += 1
                    let p = Process()
                    p.executableURL = URL(filePath: "/usr/bin/sample")
                    p.arguments = ["\(getpid())", "1", "-file", "/tmp/probe-sample-\(count).txt"]
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    try? p.run()
                    p.waitUntilExit()
                    print("PROBE sampled the main thread, late by \(late)")
                }
            }
        }
    }
}
let watch = Watch()

let shownText = "Open the 0:58 that was saved?"
let spoken = "Open the 58 seconds that were saved?"
let plain = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { NSColor.gray.setFill(); $0.fill(); return true }

func timed<T>(_ what: String, _ body: () -> T) -> T {
    let from = ContinuousClock.now
    let r = body()
    log("\(what) took \(from.duration(to: .now))")
    return r
}
func views(_ v: NSView?) -> [NSView] { v.map { [$0] + $0.subviews.flatMap { views($0) } } ?? [] }

func make(_ name: String, icon: Bool) -> (NSAlert, NSTextField) {
    log("== \(name)")
    let alert = timed("NSAlert()") { NSAlert() }
    if icon { timed("set icon") { alert.icon = plain } }
    alert.messageText = shownText
    alert.informativeText = "Name"
    timed("buttons") { _ = alert.addButton(withTitle: "Open"); _ = alert.addButton(withTitle: "Cancel") }
    timed("layout") { alert.layout() }
    let field = views(alert.window.contentView).compactMap { $0 as? NSTextField }.first { $0.stringValue == shownText }!
    return (alert, field)
}
func say(_ field: NSTextField) {
    log("field value=\(String(describing: field.accessibilityValue())) label=\(String(describing: field.accessibilityLabel())) string=\(field.stringValue) isElement=\(field.isAccessibilityElement()) cellValue=\(String(describing: field.cell?.accessibilityValue())) frame=\(field.frame)")
}
func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    let r = AXUIElementCopyAttributeValue(e, name as CFString, &v)
    if r != .success, r != .noValue, r != .attributeUnsupported { log("  \(name): error \(r.rawValue)") }
    return v
}
func tree(_ e: AXUIElement, _ depth: Int = 0) {
    let v = { (n: String) in attribute(e, n).map { "\($0)" } ?? "-" }
    log(String(repeating: "  ", count: depth) + "AX \(v("AXRole"))/\(v("AXSubrole")) title=\(v("AXTitle")) value=\(v("AXValue")) desc=\(v("AXDescription"))")
    guard depth < 6 else { return }
    for c in (attribute(e, "AXChildren") as? [AXUIElement]) ?? [] { tree(c, depth + 1) }
}
/// What an accessibility client is given for the alert's window.
func client(_ alert: NSAlert) {
    alert.window.orderFrontRegardless()
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    let app = AXUIElementCreateApplication(getpid())
    for w in (attribute(app, "AXWindows") as? [AXUIElement]) ?? [] { tree(w) }
    alert.window.orderOut(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
}
class SpokenField: NSTextField {
    override func accessibilityValue() -> Any? { spoken }
}
class SpokenCell: NSTextFieldCell {
    override func accessibilityValue() -> Any? { spoken }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
watch.run()
log("trusted=\(AXIsProcessTrusted()) \(ProcessInfo.processInfo.operatingSystemVersionString)")

do {
    let (alert, field) = make("untouched", icon: true)
    log("field \(type(of: field)) super \(String(describing: field.superclass)) cell \(type(of: field.cell!)) window \(type(of: alert.window))")
    log("chain " + sequence(first: field as NSView, next: { $0.superview }).map { "\(type(of: $0))" }.joined(separator: " < "))
    say(field)
    client(alert)
}
do {
    let (alert, field) = make("A setAccessibilityValue on the field", icon: true)
    field.setAccessibilityValue(spoken)
    say(field)
    client(alert)
}
do {
    let (alert, field) = make("B setAccessibilityValue on the cell", icon: true)
    field.cell?.setAccessibilityValue(spoken)
    say(field)
    client(alert)
}
do {
    let (alert, field) = make("C setAccessibilityLabel on the field", icon: true)
    field.setAccessibilityLabel(spoken)
    say(field)
    client(alert)
}
do {
    let (alert, field) = make("G element in place of the field", icon: true)
    field.setAccessibilityElement(false)
    field.cell?.setAccessibilityElement(false)
    let e = NSAccessibilityElement()
    e.setAccessibilityRole(.staticText)
    e.setAccessibilityValue(spoken)
    e.setAccessibilityParent(field.superview)
    e.setAccessibilityFrameInParentSpace(field.frame)
    field.superview?.setAccessibilityChildren((field.superview?.accessibilityChildren() ?? []) + [e])
    say(field)
    client(alert)
}
do {
    let (alert, field) = make("F own field in its place, by a stack or constraints", icon: true)
    log("superview \(type(of: field.superview!)) constraints on field \(field.constraints.count), on superview about it \(field.superview!.constraints.filter { $0.firstItem === field || $0.secondItem === field }.count) isStack=\(field.superview is NSStackView) tamic=\(field.translatesAutoresizingMaskIntoConstraints)")
    _ = alert
}
do {
    let (alert, field) = make("E own cell", icon: true)
    if let old = field.cell as? NSTextFieldCell {
        let cell = SpokenCell(textCell: old.stringValue)
        cell.font = old.font
        cell.alignment = old.alignment
        cell.textColor = old.textColor
        cell.wraps = old.wraps
        cell.lineBreakMode = old.lineBreakMode
        cell.isSelectable = old.isSelectable
        field.cell = cell
        alert.layout()
    }
    say(field)
    client(alert)
}
do {
    let (alert, field) = make("D class of the field", icon: true)
    log("sizes \(class_getInstanceSize(type(of: field))) \(class_getInstanceSize(SpokenField.self))")
    if type(of: field) == NSTextField.self { object_setClass(field, SpokenField.self) }
    say(field)
    client(alert)
    alert.layout()
    say(field)
}
log("samples while an icon was set: \(watch.count)")
RunLoop.main.run(until: Date().addingTimeInterval(1.5))
do {
    let (alert, field) = make("the application's own icon", icon: false)
    say(field)
    timed("read alert.icon") { _ = alert.icon }
    timed("show") { alert.window.orderFrontRegardless(); alert.window.displayIfNeeded() }
}
RunLoop.main.run(until: Date().addingTimeInterval(1))
log("samples in all: \(watch.count)")
