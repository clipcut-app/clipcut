import AVFoundation
import AppKit
import ScreenCaptureKit

typealias RGB = (Int, Int, Int)
let patches: [RGB] = [(255, 255, 255), (0, 0, 0), (128, 128, 128), (255, 0, 0), (0, 255, 0), (0, 0, 255), (239, 56, 100), (30, 144, 200)]
let sizes = [(320, 180), (1000, 600), (1280, 720)]

func center(_ i: Int, _ w: Int, _ h: Int) -> (Int, Int) { ((2 * (i % 4) + 1) * w / 8, (2 * (i / 4) + 1) * h / 4) }
func short(_ value: Any?) -> String { value.map { "\($0)" } ?? "none" }

func labels(_ buffer: CVPixelBuffer) -> String {
    let keys = [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey, kCVImageBufferCGColorSpaceKey, kCVImageBufferICCProfileKey, kCVImageBufferGammaLevelKey]
    return ["primaries", "transfer", "matrix", "space", "icc", "gamma"].enumerated().map { i, name in
        var mode = CVAttachmentMode.shouldNotPropagate
        let value = CVBufferCopyAttachment(buffer, keys[i], &mode)
        let text = value.map { v in (v as? Data).map { "\($0.count) bytes" } ?? "\(v)" }
        return "\(name)=\(text ?? "none")\(value == nil ? "" : mode == .shouldPropagate ? "(propagates)" : "(does not propagate)")"
    }.joined(separator: " ")
}
func bgra(_ buffer: CVPixelBuffer) -> [RGB] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(buffer)
    return patches.indices.map { i in
        let (x, y) = center(i, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer)); let p = base + y * row + x * 4
        return (Int(p[2]), Int(p[1]), Int(p[0]))
    }
}
func ycc(_ buffer: CVPixelBuffer) -> [RGB] {
    CVPixelBufferLockBaseAddress(buffer, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let a = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self), ar = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let b = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self), br = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    return patches.indices.map { i in
        let (x, y) = center(i, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        return (Int(a[y * ar + x]), Int(b[y / 2 * br + x / 2 * 2]), Int(b[y / 2 * br + x / 2 * 2 + 1]))
    }
}
/// What the patches should be stored as, for one matrix.
func expected(_ kr: Double, _ kb: Double) -> [RGB] {
    patches.map { p in
        let (r, g, b) = (Double(p.0) / 255, Double(p.1) / 255, Double(p.2) / 255)
        let y = kr * r + (1 - kr - kb) * g + kb * b
        return (Int((16 + 219 * y).rounded()), Int((128 + 224 * (b - y) / (2 * (1 - kb))).rounded()), Int((128 + 224 * (r - y) / (2 * (1 - kr))).rounded()))
    }
}
func off(_ a: [RGB], _ b: [RGB]) -> Int { zip(a, b).map { max(abs($0.0 - $1.0), abs($0.1 - $1.1), abs($0.2 - $1.2)) }.max()! }
func stored(_ v: [RGB]) -> String { "stored: off by \(off(v, expected(0.2126, 0.0722))) from 709, \(off(v, expected(0.299, 0.114))) from 601" }
func shown(_ v: [RGB]) -> String { "worst \(off(v, patches)) \(v.map { "\($0.0),\($0.1),\($0.2)" }.joined(separator: " "))" }

final class Taker: NSObject, SCStreamOutput, @unchecked Sendable {
    let lock = NSLock(); var got: [CVPixelBuffer] = []
    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let image = CMSampleBufferGetImageBuffer(b) else { return }
        lock.lock(); if got.count < 1 { got.append(image); print("  format description:", CMSampleBufferGetFormatDescription(b).map { extensions($0) } ?? "none") }; lock.unlock()
    }
    var first: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return got.first }
}
func extensions(_ d: CMFormatDescription) -> String {
    let e = CMFormatDescriptionGetExtensions(d) as? [String: Any] ?? [:]
    return "primaries=\(short(e["CVImageBufferColorPrimaries"])) transfer=\(short(e["CVImageBufferTransferFunction"])) matrix=\(short(e["CVImageBufferYCbCrMatrix"])) full range=\(short(e["FullRangeVideo"]))"
}
func write(_ buffer: CVPixelBuffer, _ color: [String: String]?, _ url: URL) async throws {
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 2.0] as [String: Any]]
    if let color { settings[AVVideoColorPropertiesKey] = color }
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    guard writer.canApply(outputSettings: settings, forMediaType: .video) else { print("  settings refused"); return }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.movieFragmentInterval = CMTime(value: 1, timescale: 1)
    writer.add(input); guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    for i in 0..<30 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 30)) else { throw writer.error! }
    }
    input.markAsFinished(); writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1)); await writer.finishWriting()
    if writer.status != .completed { throw writer.error! }
}
@MainActor func read(_ url: URL) async throws {
    let asset = AVURLAsset(url: url)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    print("    file:", extensions(try await track.load(.formatDescriptions)[0]))
    for format in [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
        reader.add(output); reader.startReading()
        guard let s = output.copyNextSampleBuffer(), let b = CMSampleBufferGetImageBuffer(s) else { print("    no frame"); continue }
        if format == kCVPixelFormatType_32BGRA { print("    export reader:  ", shown(bgra(b))) } else { print("    " + stored(ycc(b))); print("    decoded labels:", labels(b)) }
        reader.cancelReading()
    }
    // As the preview does: a composition in a player with a video output.
    let composition = AVMutableComposition()
    let copy = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
    try copy.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)), of: track, at: .zero)
    let item = AVPlayerItem(asset: composition)
    let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true])
    item.add(video)
    let player = AVPlayer(playerItem: item)
    var got: CVPixelBuffer?
    for _ in 0..<500 where got == nil {
        if item.status == .readyToPlay { got = video.copyPixelBuffer(forItemTime: .zero, itemTimeForDisplay: nil) }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    print("    preview player: ", got.map { shown(bgra($0)) } ?? "no picture (status \(item.status.rawValue))")
    player.replaceCurrentItem(with: nil)
    // As the timeline's pictures do.
    let generator = AVAssetImageGenerator(asset: asset)
    let image = try await generator.image(at: .zero).image
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    let context = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let v = patches.indices.map { i -> RGB in let (x, y) = center(i, w, h); let o = (y * w + x) * 4; return (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2])) }
    print("    timeline picture:", shown(v), "space:", short(image.colorSpace?.name))
}
func drawn(_ w: Int, _ h: Int) -> CVPixelBuffer {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
    let b = made!; CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b)
    for y in 0..<h { for x in 0..<w { let c = patches[y * 2 / h * 4 + x * 4 / w]; let p = base + y * row + x * 4; p[0] = UInt8(c.2); p[1] = UInt8(c.1); p[2] = UInt8(c.0); p[3] = 255 } }
    return b
}
let all709 = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
var srgb = all709
srgb[AVVideoTransferFunctionKey] = AVVideoTransferFunction_IEC_sRGB

@MainActor func run() async throws {
    print("macOS", ProcessInfo.processInfo.operatingSystemVersionString, "may record:", CGPreflightScreenCaptureAccess())
    let screen = NSScreen.screens[0]
    print("display space:", short(screen.colorSpace?.localizedName), "scale", screen.backingScaleFactor, "frame", screen.frame)
    var windows: [NSWindow] = []
    for (i, c) in patches.enumerated() {
        let w = NSWindow(contentRect: NSRect(x: 100 + 80 * (i % 4), y: Int(screen.frame.height) - 100 - 90 * (i / 4 + 1), width: 80, height: 90), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.hasShadow = false; w.level = .screenSaver
        w.backgroundColor = NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
        w.orderFrontRegardless(); w.display(); windows.append(w)
    }
    CATransaction.flush(); try await Task.sleep(nanoseconds: 1_000_000_000)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let display = try await SCShareableContent.current.displays.first { $0.displayID == CGMainDisplayID() }!
    var n = 0
    func movie(_ name: String, _ buffer: CVPixelBuffer, _ color: [String: String]?) async {
        n += 1; print("  MOVIE \(name)")
        let url = folder.appendingPathComponent("\(n).mov")
        do { try await write(buffer, color, url); try await read(url) } catch { print("    failed:", error) }
    }
    for (w, h) in sizes {
        print("=== \(w)x\(h), real capture")
        let s = SCStreamConfiguration()
        s.width = w; s.height = h; s.sourceRect = CGRect(x: 100, y: 100, width: 320, height: 180); s.scalesToFit = true
        s.minimumFrameInterval = CMTime(value: 1, timescale: 60); s.showsCursor = false
        s.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        s.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        s.colorSpaceName = CGColorSpace.sRGB
        let taker = Taker()
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: s, delegate: nil)
        try stream.addStreamOutput(taker, type: .screen, sampleHandlerQueue: DispatchQueue(label: "taker"))
        try await stream.startCapture()
        for _ in 0..<500 where taker.first == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        try await stream.stopCapture()
        if let real = taker.first {
            print("  buffer labels:", labels(real)); print("  buffer " + stored(ycc(real)))
            await movie("real, as the recorder writes it now", real, nil)
            await movie("real, all 709 named", real, all709)
            await movie("real, sRGB transfer named", real, srgb)
            CVBufferRemoveAllAttachments(real); print("  stripped:", labels(real))
            await movie("real without labels, as now", real, nil)
            await movie("real without labels, all 709 named", real, all709)
            await movie("real without labels, sRGB transfer named", real, srgb)
        } else { print("  no frame") }
        print("=== \(w)x\(h), drawn BGRA")
        let made = drawn(w, h)
        await movie("BGRA, as now", made, nil)
        await movie("BGRA, all 709 named", made, all709)
        await movie("BGRA, sRGB transfer named", made, srgb)
        CVBufferSetAttachment(made, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(made, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(made, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        await movie("BGRA with sRGB labels on the buffer, as now", made, nil)
    }
}
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await run() } catch { print("FAILED:", error); exit(1) }
    exit(0)
}
app.run()
