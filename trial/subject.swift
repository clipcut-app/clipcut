import AppKit
// An app with a teal window. Lines on standard input say what it shows next.
final class Menu: NSObject { @objc func none() {} }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let keep = Menu()
func box(_ color: NSColor, _ rect: NSRect) -> NSView {
    let v = NSView(frame: rect); v.wantsLayer = true; v.layer?.backgroundColor = color.cgColor; return v
}
let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
let teal = NSColor(srgbRed: 0, green: 0.6, blue: 0.6, alpha: 1)
let main = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 600, height: 400), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
main.title = "Subject"
main.collectionBehavior = [.fullScreenPrimary]
main.contentView = box(teal, NSRect(x: 0, y: 0, width: 600, height: 400))
main.isReleasedWhenClosed = false
func plain(_ rect: NSRect, _ mask: NSWindow.StyleMask = [.titled]) -> NSWindow {
    let w = NSWindow(contentRect: rect, styleMask: mask, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = box(red, NSRect(origin: .zero, size: rect.size))
    return w
}
let sheet = plain(NSRect(x: 0, y: 0, width: 300, height: 200))
let bigsheet = plain(NSRect(x: 0, y: 0, width: 800, height: 300))
var blink: Timer?
let child = plain(NSRect(x: 300, y: 250, width: 200, height: 150), [.borderless])
let second = plain(NSRect(x: 350, y: 250, width: 250, height: 150))
let palette = NSPanel(contentRect: NSRect(x: 350, y: 250, width: 200, height: 150), styleMask: [.titled, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
palette.isFloatingPanel = true; palette.hidesOnDeactivate = false
palette.contentView = box(red, NSRect(x: 0, y: 0, width: 200, height: 150))
let pop = NSPopover(); pop.behavior = .applicationDefined; pop.animates = false
let pc = NSViewController(); pc.view = box(red, NSRect(x: 0, y: 0, width: 180, height: 120)); pop.contentViewController = pc
let menu = NSMenu()
for n in 0..<8 {
    let i = NSMenuItem(title: "Item \(n)", action: #selector(Menu.none), keyEquivalent: ""); i.target = keep
    i.view = box(red, NSRect(x: 0, y: 0, width: 200, height: 22)); menu.addItem(i)
}
let alert = NSAlert(); alert.messageText = "Delete this?"; alert.addButton(withTitle: "OK")
let save = NSSavePanel()
var mover: Timer?
func act(_ line: String) {
    switch line {
    case "sheet": main.beginSheet(sheet)
    case "sheet-off": main.endSheet(sheet)
    case "alert": alert.beginSheetModal(for: main)
    case "alert-off": main.endSheet(alert.window)
    case "save": save.beginSheetModal(for: main) { _ in }
    case "save-off": save.cancel(nil)
    case "child": main.addChildWindow(child, ordered: .above)
    case "floatchild": child.setFrameOrigin(NSPoint(x: 300, y: 250)); main.addChildWindow(child, ordered: .above); child.level = .floating
    case "floatchild-off": main.removeChildWindow(child); child.orderOut(nil); child.level = .normal
    case "outside": child.setFrame(NSRect(x: 650, y: 250, width: 200, height: 150), display: true); main.addChildWindow(child, ordered: .above)
    case "bigsheet": main.beginSheet(bigsheet)
    case "bigsheet-off": main.endSheet(bigsheet)
    case "leftpop": pop.animates = true; pop.show(relativeTo: NSRect(x: 5, y: 200, width: 10, height: 10), of: main.contentView!, preferredEdge: .minX)
    case "leftpop-off": pop.close()
    case "small": main.setFrame(NSRect(x: 250, y: 250, width: 300, height: 240), display: true)
    case "still": blink?.invalidate()
    case "left": child.setFrame(NSRect(x: 50, y: 500, width: 200, height: 150), display: true); main.addChildWindow(child, ordered: .above)
    case "left-off": main.removeChildWindow(child); child.orderOut(nil)
    case "outside-off": main.removeChildWindow(child); child.orderOut(nil)
    case "lowmenu":
        let t = Timer(timeInterval: 4, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(t, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 500, y: 60), in: main.contentView)
    case "wide": child.setFrame(NSRect(x: 50, y: 200, width: 900, height: 100), display: true); main.addChildWindow(child, ordered: .above)
    case "wide-off": main.removeChildWindow(child); child.orderOut(nil)
    case "move":
        var n = 0.0
        let t = Timer(timeInterval: 1 / 60, repeats: true) { _ in n += 1; main.setFrameOrigin(NSPoint(x: 150 + 50 * sin(n / 10), y: 150)) }
        RunLoop.main.add(t, forMode: .common); mover = t
    case "move-off": mover?.invalidate(); main.setFrameOrigin(NSPoint(x: 150, y: 150))
    case "edge": main.setFrameOrigin(NSPoint(x: NSScreen.screens[0].frame.maxX - 300, y: 150))
    case "edge-off": main.setFrameOrigin(NSPoint(x: 150, y: 150))
    case "child-off": main.removeChildWindow(child); child.orderOut(nil)
    case "second": second.makeKeyAndOrderFront(nil)
    case "second-off": second.orderOut(nil)
    case "palette": palette.orderFront(nil)
    case "palette-off": palette.orderOut(nil)
    case "popover": pop.show(relativeTo: NSRect(x: 250, y: 200, width: 10, height: 10), of: main.contentView!, preferredEdge: .minY)
    case "popover-off": pop.close()
    case "menu":
        // Ends by itself: a menu runs its own event loop.
        let t = Timer(timeInterval: 4, repeats: false) { _ in menu.cancelTracking() }
        RunLoop.main.add(t, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 200, y: 300), in: main.contentView)
    case "full", "full-off": main.toggleFullScreen(nil)
    case "mini": main.miniaturize(nil)
    case "mini-off": main.deminiaturize(nil)
    case "hide": app.hide(nil)
    case "hide-off": app.unhide(nil)
    default: break
    }
}
DispatchQueue.main.async {
    main.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true)
    // Redraws a little, as a window in use does.
    var k = 0
    blink = Timer(timeInterval: 1 / 60, repeats: true) { _ in k += 1; main.contentView?.layer?.backgroundColor = NSColor(srgbRed: 0, green: 0.6, blue: k % 2 == 0 ? 0.6 : 0.63, alpha: 1).cgColor }
    RunLoop.main.add(blink!, forMode: .common)
    print("window \(main.windowNumber)"); fflush(stdout)
}
Thread.detachNewThread {
    while let line = readLine() {
        let timer = Timer(timeInterval: 0, repeats: false) { _ in act(line) }
        RunLoop.main.add(timer, forMode: .common)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
    exit(0)
}
app.run()
