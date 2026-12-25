import AppKit

// A small window that changes colour ten times a second while the file named by the first
// argument exists, and is still otherwise.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(
    contentRect: NSRect(x: 60, y: 60, width: 160, height: 160), styleMask: [.borderless], backing: .buffered,
    defer: false)
window.level = .screenSaver
window.backgroundColor = .red
window.orderFrontRegardless()
let path = CommandLine.arguments[1]
var isBlue = false
let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    guard FileManager.default.fileExists(atPath: path) else { return }
    isBlue.toggle()
    window.backgroundColor = isBlue ? .blue : .red
    window.display()
}
withExtendedLifetime(timer) { app.run() }
