import AppKit

// TEMPORARY: when a process cannot read the system's arrow, and what helps.
func look(_ label: String) {
    let cursor = NSCursor.arrow
    let size = cursor.image.size
    let reps = cursor.image.representations.map { "\(type(of: $0)) \($0.pixelsWide)x\($0.pixelsHigh)" }
    let width = Int(size.width * 10)
    let height = Int(size.height * 10)
    let stored = cursor.image.representations.filter { $0.pixelsWide >= width }.min { $0.pixelsWide < $1.pixelsWide }
    let own = stored?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    var rect = CGRect(x: 0, y: 0, width: width, height: height)
    let image = own ?? cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    var solid = 0
    if let image, width > 0, height > 0, width < 4000, height < 4000 {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        for index in stride(from: 3, to: pixels.count, by: 4) where pixels[index] > 0 { solid += 1 }
    }
    let app = NSApp == nil ? "no app" : "app"
    print(
        "ARROW \(label) [\(app)]: \(size.width)x\(size.height), hot \(cursor.hotSpot), own \(own != nil),",
        "image \(image != nil), \(solid) solid, \(solid == 0 ? "MISSING" : "ok"), \(reps)")
}

let mode = CommandLine.arguments.dropFirst().first ?? "plain"
switch mode {
case "app": _ = NSApplication.shared
case "load": print("NSApplicationLoad \(NSApplicationLoad())")
default: break
}
for wait in [0, 0.1, 0.4, 1] {
    if wait > 0 { RunLoop.main.run(until: Date(timeIntervalSinceNow: wait)) }
    look("\(mode) +\(wait)")
}
if mode == "plain" {
    _ = NSApplication.shared
    look("plain, then app")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    look("plain, then app +0.3")
}
