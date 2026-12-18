import CoreVideo
import IOSurface
import Testing

// Temporary probe: shows how CVPixelBufferPool reuses buffers on macOS. Removed before review.
@Suite struct PoolReuseProbeTests {
    @Test func probe() {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 96,
            kCVPixelBufferHeightKey as String: 64,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        var created: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        guard let pool = created else { return }
        let key = "io.github.clipcut-app.probe" as CFString
        for index in 0..<4 {
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else {
                print("PROBE \(index) no buffer or surface")
                continue
            }
            let hasAttachment = CVBufferCopyAttachment(buffer, key, nil) != nil
            let hasSurfaceValue = IOSurfaceCopyValue(surface, key) != nil
            print(
                "PROBE \(index) buffer=\(ObjectIdentifier(buffer).hashValue) surface=\(IOSurfaceGetID(surface))",
                "attachment=\(hasAttachment) surfaceValue=\(hasSurfaceValue)")
            CVBufferSetAttachment(buffer, key, kCFBooleanTrue, .shouldNotPropagate)
            IOSurfaceSetValue(surface, key, kCFBooleanTrue)
        }
    }
}
