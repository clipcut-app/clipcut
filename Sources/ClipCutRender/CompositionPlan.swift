import ClipCutCore
import Foundation

/// Everything the compositor needs from a project, worked out once.
///
/// Build a new plan when the project changes, not per frame: it holds the
/// project's ``TimelineMap``, which costs up to a millisecond to build, and its
/// ``ZoomCamera``. Reading the pointer events is the slow part, so keep one
/// ``PointerTrack`` and one ``CursorPath`` per recording and pass both to
/// ``init(project:pointer:cursor:)``.
public struct CompositionPlan: Sendable {
    /// Maps output time to source time. Decoders use it to pick the frame for a time.
    public let map: TimelineMap
    /// How the picture moves for the project's zooms, by source time.
    let camera: ZoomCamera
    public let recordingWidth: Int
    public let recordingHeight: Int
    /// The project's style with every value clamped to its documented range.
    public let style: Style
    /// Where the pointer was, by source time. Without one no cursor is drawn.
    let cursorPath: CursorPath?
    /// The project's cursor size, clamped to its documented range.
    let cursorScale: Double
    /// How much the cursor's path is smoothed, clamped to its documented range.
    let cursorSmoothing: Double

    /// Recording pixels in a point of the recorded display, which sets the size of the
    /// cursor at a scale of 1. 2 for a recording that does not say.
    let pixelsPerPoint: Double

    /// Gradient ends in Oklab with straight alpha. A solid background has equal ends.
    let backgroundFrom: SIMD4<Float>
    let backgroundTo: SIMD4<Float>

    /// Reads the events into a ``PointerTrack`` first. Code that makes a plan for every
    /// edit of a project keeps one track and one path and uses ``init(project:pointer:cursor:)``.
    ///
    /// - Parameter events: The recording's pointer events, which zooms follow. With none,
    ///   a zoom that follows the pointer stays on the middle.
    public init(project: Project, events: [InputEvent] = []) {
        self.init(
            project: project, pointer: PointerTrack(events: events, recording: project.recording),
            cursor: CursorPath(events: events, recording: project.recording))
    }

    /// A plan from pointer positions that were read once. Nothing here grows with the
    /// number of events in the track.
    ///
    /// - Parameter pointer: The track of this recording's events. One made for a recording
    ///   of another pixel size is not followed: zooms that follow the pointer stay on the middle.
    /// - Parameter cursor: Where the cursor is drawn, from the same events. With `nil`, or
    ///   a path made for a recording of another pixel size, no cursor is drawn. There is no
    ///   default, so a caller that keeps a track cannot leave the cursor out by oversight.
    public init(project: Project, pointer: PointerTrack, cursor: CursorPath?) {
        let map = project.timeline.makeMap()
        self.map = map
        // A zoom with no kept footage in its range is left out. The camera would still be
        // pulling back from it for half a second after its end, in footage that was kept.
        var shown = project
        shown.zoom.regions = project.zoom.regions.filter { Self.hasKeptFootage(in: $0.range, of: map.keptSegments) }
        camera = ZoomCamera(project: shown, pointer: pointer)
        recordingWidth = max(1, project.recording.pixelWidth)
        recordingHeight = max(1, project.recording.pixelHeight)
        let recording = project.recording
        pixelsPerPoint = recording.assumedPixelsPerPoint
        let isSameSize = cursor?.pixelWidth == recording.pixelWidth && cursor?.pixelHeight == recording.pixelHeight
        cursorPath = isSameSize ? cursor : nil
        cursorScale = project.cursor.scale.isNaN ? 1 : project.cursor.scale.clamped(to: CursorSettings.scaleRange)
        cursorSmoothing =
            project.cursor.smoothing.isNaN ? 0 : project.cursor.smoothing.clamped(to: CursorSettings.smoothingRange)
        var style = project.style
        style.padding = style.padding.clamped(to: Style.paddingRange)
        style.cornerRadius = style.cornerRadius.clamped(to: Style.cornerRadiusRange)
        style.shadow = style.shadow.clamped(to: Style.shadowRange)
        self.style = style
        switch style.background {
        case .solid(let color):
            backgroundFrom = Oklab.convert(color)
            backgroundTo = backgroundFrom
        case .linearGradient(let from, let to, _):
            backgroundFrom = Oklab.convert(from)
            backgroundTo = Oklab.convert(to)
        }
    }

    /// The part of the recording shown at an output time. It is ``CameraView/whole`` with
    /// zoom off, between zooms and outside the edited video.
    ///
    /// The camera is asked for the source time of the output time, and a zoom whose whole
    /// range was cut or trimmed away is left out, so a zoom in removed footage is never
    /// seen. At a cut the view jumps with the picture.
    ///
    /// A zoom happens inside the recording's rectangle, which stays where
    /// ``layout(width:height:)`` puts it. A point `p` of the recording, from (0, 0) at its
    /// top left to (1, 1) at its bottom right, is drawn at
    /// `((p - center) * scale + 0.5) * rectangle size + rectangle origin`.
    public func view(atOutput time: MediaTime) -> CameraView {
        guard let sourceTime = map.sourceTime(atOutput: time) else { return .whole }
        return camera.view(at: sourceTime)
    }

    /// Whether any of `segments` overlaps `range`. The segments are in order and apart.
    private static func hasKeptFootage(in range: TimeRange, of segments: [TimeRange]) -> Bool {
        // The first segment that ends after the range starts is the only one to check.
        var low = 0
        var high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].end > range.start { high = middle } else { low = middle + 1 }
        }
        return low < segments.count && segments[low].start < range.end
    }

    /// The part of the source a view shows. xy: its top left corner. zw: its size. Both
    /// are fractions of the recording, finite and inside it whatever the view holds, so a
    /// bad view can never reach the GPU. A scale of 1 or less gives exactly (0, 0, 1, 1).
    static func crop(for view: CameraView) -> SIMD4<Float> {
        let scale = view.scale.isFinite ? min(max(view.scale, 1), ZoomRegion.scaleRange.upperBound) : 1
        let size = 1 / scale
        func origin(_ center: Double) -> Float {
            Float(min(max((center.isNaN ? 0.5 : center) - size / 2, 0), 1 - size))
        }
        return SIMD4(origin(view.center.x), origin(view.center.y), Float(size), Float(size))
    }

    /// Where the recording and its shadow sit in an output frame of the given size.
    ///
    /// Padding, corner radius and shadow are fractions of the frame's shorter side,
    /// so the same project looks the same at every output size.
    public func layout(width: Int, height: Int) -> CompositionLayout {
        let frameWidth = Double(max(1, width))
        let frameHeight = Double(max(1, height))
        let shorterSide = min(frameWidth, frameHeight)
        let padding = style.padding * shorterSide
        let scale = min(
            (frameWidth - 2 * padding) / Double(recordingWidth),
            (frameHeight - 2 * padding) / Double(recordingHeight))
        // Whole pixels keep the edges sharp and the result the same on every GPU.
        let rectWidth = max(1, (Double(recordingWidth) * scale).rounded())
        let rectHeight = max(1, (Double(recordingHeight) * scale).rounded())
        let rect = PixelRect(
            x: Int(((frameWidth - rectWidth) / 2).rounded()),
            y: Int(((frameHeight - rectHeight) / 2).rounded()),
            width: Int(rectWidth),
            height: Int(rectHeight))
        // Grows evenly from none at 0. The default, 0.5, is a Gaussian with a 24 px
        // standard deviation (a CSS blur of 48 px), dropped 24 px at 45% opacity in a
        // frame of the reference size: the shadow the app's designs show.
        let strength = style.shadow
        let blur = shorterSide * strength * 48 / Style.referenceSize
        return CompositionLayout(
            recordingRect: rect,
            cornerRadius: style.cornerRadius * shorterSide,
            shadowBlur: blur,
            shadowOpacity: 0.9 * strength,
            shadowOffset: blur)
    }

    func uniforms(
        width: Int, height: Int, sourceWidth: Int, sourceHeight: Int, sourceIsEncoded: Bool, encodeOutput: Bool,
        view: CameraView = .whole, cursor: CursorFrame? = nil, cursorTexels: (width: Int, height: Int) = (1, 1)
    ) -> CompositorUniforms {
        let layout = layout(width: width, height: height)
        let rect = layout.recordingRect
        let crop = Self.crop(for: view)
        var gradient = SIMD4<Float>(0, 0, 0, 0)
        if case .linearGradient(_, _, let angle) = style.background, angle.isFinite {
            // 0 degrees runs left to right and 90 top to bottom, with y pointing down.
            // As in CSS, the gradient line is long enough for the corners to reach both ends.
            // Any finite angle is allowed, and a huge one would overflow in radians.
            let radians = angle.truncatingRemainder(dividingBy: 360) * .pi / 180
            let direction = (x: cos(radians), y: sin(radians))
            let length = abs(Double(width) * direction.x) + abs(Double(height) * direction.y)
            let step = (x: direction.x / length, y: direction.y / length)
            let offset = 0.5 - (Double(width) / 2 * step.x + Double(height) / 2 * step.y)
            gradient = SIMD4(Float(step.x), Float(step.y), Float(offset), 0)
        }
        // The cursor picture's texels in an output pixel, along the axis with more of them,
        // as a level of its mipmaps.
        var cursorLevel = 0.0
        if let cursor {
            let across = Double(max(1, cursorTexels.width)) / cursor.width
            let down = Double(max(1, cursorTexels.height)) / cursor.height
            cursorLevel = max(0, log2(max(across, down)))
        }
        return CompositorUniforms(
            backgroundFrom: backgroundFrom,
            backgroundTo: backgroundTo,
            gradient: gradient,
            rect: SIMD4(
                Float(rect.x), Float(rect.y), Float(rect.x + rect.width), Float(rect.y + rect.height)),
            shape: SIMD4(
                Float(layout.cornerRadius), Float(layout.shadowBlur), Float(layout.shadowOpacity),
                Float(layout.shadowOffset)),
            // A whole view multiplies by exactly 1, so the values match those without zooms.
            sampling: SIMD4(
                Float(sourceWidth) / Float(rect.width) * crop.z, Float(sourceHeight) / Float(rect.height) * crop.w,
                sourceIsEncoded ? 1 : 0, encodeOutput ? 1 : 0),
            crop: crop,
            cursor: cursor.map {
                SIMD4(Float($0.x), Float($0.y), Float($0.x + $0.width), Float($0.y + $0.height))
            } ?? SIMD4(0, 0, 0, 0),
            cursorSampling: SIMD4(Float(cursorLevel), 0, 0, 0))
    }
}

/// A rectangle in output pixels, from the top left.
public struct PixelRect: Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct CompositionLayout: Hashable, Sendable {
    public var recordingRect: PixelRect
    /// In output pixels.
    public var cornerRadius: Double
    /// Standard deviation of the shadow's Gaussian blur, in output pixels.
    public var shadowBlur: Double
    public var shadowOpacity: Double
    /// How far the shadow drops below the recording, in output pixels.
    public var shadowOffset: Double
}

/// Matches `Uniforms` in the compositor shader. Only `SIMD4<Float>` fields, so the
/// layout is the same on both sides: nine 16-byte vectors, nothing in between.
struct CompositorUniforms {
    var backgroundFrom: SIMD4<Float>
    var backgroundTo: SIMD4<Float>
    /// xy: gradient direction divided by its length in pixels. z: offset, so that
    /// `dot(pixel, xy) + z` is 0 at the start of the gradient and 1 at the end.
    var gradient: SIMD4<Float>
    /// Recording rectangle: min x, min y, max x, max y.
    var rect: SIMD4<Float>
    /// Corner radius, shadow blur, shadow opacity, shadow offset.
    var shape: SIMD4<Float>
    /// xy: source texels per output pixel. z: 1 if the source gives stored sRGB values, 0 if light.
    /// w: 1 to encode sRGB on output.
    var sampling: SIMD4<Float>
    /// The part of the source drawn in the rectangle. xy: top left corner. zw: size.
    /// Fractions of the source; (0, 0, 1, 1) is all of it.
    var crop: SIMD4<Float>
    /// Where the cursor picture is drawn: min x, min y, max x, max y in pixels. All zero
    /// draws no cursor.
    var cursor: SIMD4<Float>
    /// x: the level of the cursor picture's mipmaps to read.
    var cursorSampling: SIMD4<Float>
}

/// Gradients are mixed in Oklab, so the middle of a gradient between two saturated
/// colours stays bright instead of turning grey.
enum Oklab {
    /// Oklab lightness, a, b and straight alpha for an sRGB colour.
    static func convert(_ color: RGBAColor) -> SIMD4<Float> {
        let r = linear(color.red)
        let g = linear(color.green)
        let b = linear(color.blue)
        let l = cbrt(0.412_221_470_8 * r + 0.536_332_536_3 * g + 0.051_445_992_9 * b)
        let m = cbrt(0.211_903_498_2 * r + 0.680_699_545_1 * g + 0.107_396_956_6 * b)
        let s = cbrt(0.088_302_461_9 * r + 0.281_718_837_6 * g + 0.629_978_700_5 * b)
        return SIMD4(
            Float(0.210_454_255_3 * l + 0.793_617_785_0 * m - 0.004_072_046_8 * s),
            Float(1.977_998_495_1 * l - 2.428_592_205_0 * m + 0.450_593_709_9 * s),
            Float(0.025_904_037_1 * l + 0.782_771_766_2 * m - 0.808_675_766_0 * s),
            Float(color.alpha) / 255)
    }

    static func linear(_ component: UInt8) -> Double {
        let value = Double(component) / 255
        return value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}

extension Double {
    /// NaN becomes the lower bound, so a bad value can never reach the GPU.
    fileprivate func clamped(to range: ClosedRange<Double>) -> Double {
        isNaN ? range.lowerBound : Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
