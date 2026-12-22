// Temporary: how players show a video that names the Rec. 709 curve or the sRGB one.
import AVFoundation
import AppKit

let greys: [UInt8] = [16, 32, 64, 96, 128, 160, 192, 224]
// Blue, green, red.
let colours: [(String, [UInt8])] =
    greys.map { ("grey \($0)", [$0, $0, $0]) } + [
        ("olive 4A5233", [0x33, 0x52, 0x4A]), ("red C83232", [0x32, 0x32, 0xC8]),
        ("green 32A050", [0x50, 0xA0, 0x32]), ("blue 3264C8", [0xC8, 0x64, 0x32]),
    ]
let (width, height, columns, rows) = (1280, 720, 4, 3)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func colour(x: Int, y: Int) -> [UInt8] { colours[(y * rows / height) * columns + x * columns / width].1 }

func fill(_ base: UnsafeMutableRawPointer, row: Int) {
    let p = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width {
            let c = colour(x: x, y: y)
            for i in 0..<3 { p[y * row + x * 4 + i] = c[i] }
            p[y * row + x * 4 + 3] = 255
        }
    }
}

func reference(to url: URL) {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { fill($0.baseAddress!, row: width * 4) }
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let context = CGContext(
        data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB,
        bitmapInfo: info)!
    let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(file, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(file))
}

/// Writes the movie as Save MP4 does, naming `curve` on the file and on each frame.
func movie(to url: URL, curve: (file: String, frame: CFString)) async throws {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: curve.file,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 4_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
    writer.add(input)
    precondition(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for index in 0..<900 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        if index == 0 { fill(CVPixelBufferGetBaseAddress(buffer)!, row: CVPixelBufferGetBytesPerRow(buffer)) } else {
            memcpy(
                CVPixelBufferGetBaseAddress(buffer)!, firstFrame!, CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        if index == 0 {
            firstFrame = malloc(CVPixelBufferGetBytesPerRow(buffer) * height)
            memcpy(firstFrame!, CVPixelBufferGetBaseAddress(buffer)!, CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, curve.frame),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
        precondition(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: 900, timescale: 30))
    await writer.finishWriting()
    precondition(writer.status == .completed, "\(String(describing: writer.error))")
}
nonisolated(unsafe) var firstFrame: UnsafeMutableRawPointer?

/// The colours in `rect` of a picture, turned into sRGB, at the middle of each patch.
func print(_ name: String, _ image: CGImage, in rect: CGRect) {
    let (w, h) = (image.width, image.height)
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let info = CGImageAlphaInfo.premultipliedLast.rawValue
    let context = CGContext(
        data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB, bitmapInfo: info)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let shown = (0..<colours.count).map { i -> String in
        let x = Int(rect.minX + rect.width * (CGFloat(i % columns) + 0.5) / CGFloat(columns))
        let y = Int(rect.minY + rect.height * (CGFloat(i / columns) + 0.5) / CGFloat(rows))
        guard x < w, y < h, x >= 0, y >= 0 else { return "outside" }
        let at = (y * w + x) * 4
        return i < greys.count ? "\(bytes[at + 1])" : "\(bytes[at])/\(bytes[at + 1])/\(bytes[at + 2])"
    }
    Swift.print("  \(name): \(shown.joined(separator: " "))")
}

/// What the file names, and its pictures as three parts of AVFoundation give them.
func read(_ url: URL) async throws {
    let asset = AVURLAsset(url: url)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let format = try await track.load(.formatDescriptions)[0]
    let named = [
        kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
        kCMFormatDescriptionExtension_YCbCrMatrix,
    ].map { CMFormatDescriptionGetExtension(format, extensionKey: $0).map { "\($0)" } ?? "none" }
    Swift.print(url.lastPathComponent, named)
    for (name, type) in [("stored luma", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), ("BGRA as decoded", kCVPixelFormatType_32BGRA)] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: type])
        reader.add(output)
        precondition(reader.startReading())
        guard let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let planar = CVPixelBufferIsPlanar(buffer)
        let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0)! : CVPixelBufferGetBaseAddress(buffer)!
        let row = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let values = (0..<colours.count).map { i -> Int in
            let x = width * (2 * (i % columns) + 1) / (2 * columns)
            let y = height * (2 * (i / columns) + 1) / (2 * rows)
            return Int(base.load(fromByteOffset: y * row + (planar ? x : x * 4 + 1), as: UInt8.self))
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        Swift.print("  \(name): \(values.map(String.init).joined(separator: " "))")
        reader.cancelReading()
    }
    let generator = AVAssetImageGenerator(asset: asset)
    let still = try await generator.image(at: CMTime(value: 1, timescale: 1)).image
    print("still picture, as sRGB (Quick Look, the timeline)", still, in: CGRect(x: 0, y: 0, width: still.width, height: still.height))
}

/// The largest window of an app, as (id, frame).
func window(of owner: String) -> (CGWindowID, CGRect)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { item -> (CGWindowID, CGRect)? in
        guard let name = item[kCGWindowOwnerName as String] as? String, name.contains(owner),
            let id = item[kCGWindowNumber as String] as? CGWindowID, (item[kCGWindowLayer as String] as? Int) == 0,
            let bounds = item[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 300, frame.height > 200
        else { return nil }
        return (id, frame)
    }.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
}

/// The screen where the window is. Only numbers are printed, and the picture is deleted.
func capture(_ id: CGWindowID) -> CGImage? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("shot-\(id).png")
    defer { try? FileManager.default.removeItem(at: url) }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    tool.arguments = ["-x", "-o", "-l\(id)", url.path]
    try? tool.run()
    tool.waitUntilExit()
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
}

/// Where the page's magenta begins and how wide it is, in pixels of the picture.
func page(in image: CGImage) -> (x: Int, y: Int, width: Int)? {
    let (w, h) = (image.width, image.height)
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let context = CGContext(
        data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    func isPage(_ x: Int, _ y: Int) -> Bool {
        let at = (y * w + x) * 4
        return bytes[at] > 200 && bytes[at + 1] < 90 && bytes[at + 2] > 200
    }
    for y in 0..<h {
        let row = (0..<w).filter { isPage($0, y) }
        if row.count > w / 2 { return (row.first!, y, row.last! - row.first! + 1) }
    }
    return nil
}

@main struct Labels {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = CommandLine.arguments
        let folder = URL(fileURLWithPath: arguments[2])
        switch arguments[1] {
        case "make":
            reference(to: folder.appendingPathComponent("reference.png"))
            try await movie(
                to: folder.appendingPathComponent("rec709.mp4"),
                curve: (AVVideoTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_ITU_R_709_2))
            try await movie(
                to: folder.appendingPathComponent("srgb.mp4"),
                curve: (AVVideoTransferFunction_IEC_sRGB, kCVImageBufferTransferFunction_sRGB))
            Swift.print("drawn:", colours.map(\.0).joined(separator: ", "))
            for name in ["rec709.mp4", "srgb.mp4"] { try await read(folder.appendingPathComponent(name)) }
        case "window":
            // The whole window is the video.
            guard let (id, frame) = window(of: arguments[3]), let image = capture(id) else {
                Swift.print("  no window of \(arguments[3])")
                break
            }
            Swift.print("  window \(Int(frame.width))x\(Int(frame.height)), picture \(image.width)x\(image.height)")
            // Under a title bar, if the window is taller than the video.
            let videoHeight = CGFloat(image.width) * CGFloat(height) / CGFloat(width)
            let top = max(0, CGFloat(image.height) - videoHeight)
            print(arguments[4], image, in: CGRect(x: 0, y: top, width: CGFloat(image.width), height: videoHeight))
        case "page":
            guard let (id, frame) = window(of: arguments[3]), let image = capture(id) else {
                Swift.print("  no window of \(arguments[3])")
                break
            }
            let scale = CGFloat(image.width) / frame.width
            guard let start = page(in: image) else {
                Swift.print("  \(arguments[3]) does not show the page")
                break
            }
            for (index, name) in ["reference picture", "names Rec. 709", "names sRGB"].enumerated() {
                let place = CGRect(
                    x: CGFloat(start.x) + (20 + CGFloat(index) * 260) * scale, y: CGFloat(start.y) + 20 * scale,
                    width: 240 * scale, height: 135 * scale)
                print("\(arguments[3]), \(name)", image, in: place)
            }
        default: break
        }
    }
}
