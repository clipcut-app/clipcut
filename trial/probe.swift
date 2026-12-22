import AVFoundation
import AppKit
import Foundation

setlinebuf(stdout)
/// How many pixels of a BGRA picture are see-through. `nil` if it has no memory to read.
func seeThrough(_ buffer: CVPixelBuffer) -> Int? {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let row = CVPixelBufferGetBytesPerRow(buffer)
    var count = 0
    for y in 0..<CVPixelBufferGetHeight(buffer) {
        for x in 0..<CVPixelBufferGetWidth(buffer) where base.load(fromByteOffset: y * row + x * 4 + 3, as: UInt8.self) != 255 {
            count += 1
        }
    }
    return count
}

let lock = NSLock()
var totals: [String: (frames: Int, empty: Int, partly: Int)] = [:]
let end = Date().addingTimeInterval(240)

func decode(_ path: String, copies: Bool) {
    let name = "\(path) \(copies ? "copied" : "not copied")"
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard let track = asset.tracks(withMediaType: .video).first else { return print("no track in \(path)") }
    while Date() < end {
        autoreleasepool {
            guard let reader = try? AVAssetReader(asset: asset) else { return }
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ])
            output.alwaysCopiesSampleData = copies
            reader.add(output)
            guard reader.startReading() else { return print("\(name): \(String(describing: reader.error))") }
            var frame = 0
            while let sample = output.copyNextSampleBuffer() {
                guard let buffer = CMSampleBufferGetImageBuffer(sample), let clear = seeThrough(buffer) else { continue }
                let all = CVPixelBufferGetWidth(buffer) * CVPixelBufferGetHeight(buffer)
                var later = 0
                if clear > 0 {
                    // Does the picture come after all?
                    usleep(50_000)
                    later = seeThrough(buffer) ?? -1
                }
                lock.lock()
                var total = totals[name] ?? (0, 0, 0)
                total.frames += 1
                if clear == all { total.empty += 1 } else if clear > 0 { total.partly += 1 }
                totals[name] = total
                if clear > 0 {
                    print("\(name): frame \(frame), \(clear) of \(all) pixels see-through, \(later) after 50 ms, flags \(CMSampleBufferDataIsReady(sample)) status \(reader.status.rawValue)")
                }
                lock.unlock()
                frame += 1
            }
        }
    }
}

let group = DispatchGroup()
for (path, copies) in [
    ("trial/recorded.mov", false), ("trial/recorded.mov", false), ("trial/recorded.mov", true),
    ("trial/exported.mp4", false),
] {
    group.enter()
    Thread.detachNewThread {
        decode(path, copies: copies)
        group.leave()
    }
}

// The arrow, read as the app reads it.
_ = NSApplication.shared
var (arrows, blank, missing) = (0, 0, 0)
while Date() < end {
    autoreleasepool {
        arrows += 1
        let image = NSCursor.arrow.image
        let stored = image.representations.filter { $0.pixelsWide >= 280 }.min { $0.pixelsWide < $1.pixelsWide }
        guard let picture = stored?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            missing += 1
            return
        }
        var pixels = [UInt8](repeating: 0, count: 280 * 400 * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: 280, height: 400, bitsPerComponent: 8, bytesPerRow: 280 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .high
            context?.draw(picture, in: CGRect(x: 0, y: 0, width: 280, height: 400))
        }
        if !pixels.contains(where: { $0 != 0 }) { blank += 1 }
    }
    usleep(2_000)
}
group.wait()
for (name, total) in totals.sorted(by: { $0.key < $1.key }) {
    print("TOTAL \(name): \(total.frames) frames, \(total.empty) empty, \(total.partly) partly empty")
}
print("TOTAL arrows: \(arrows), \(blank) blank, \(missing) without a picture")
