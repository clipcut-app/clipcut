import ClipCutCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization

/// What the source needs of a stream, so its starting and stopping can be tested without a screen.
protocol CaptureStream: AnyObject {
    func startCapture() async throws
    func stopCapture() async throws
}

extension SCStream: CaptureStream {}

/// Records one display with ScreenCaptureKit.
///
/// The pointer is left out of the picture, so it can be drawn again later at any size, and
/// so are the windows of the process that records. Frames are the display's own size in
/// pixels and keep that size for the whole recording. The system only sends a frame when
/// the picture changes; while it is still, the newest picture is delivered again a few
/// times a second, and once more at the moment of `stop()`.
///
/// Pointer moves, clicks and scrolls are delivered as pointer events, positioned on the
/// recorded display in pixels and timed on the frames' clock, so every recording can have
/// a cursor drawn again later. They come through a listen-only event tap that never asks
/// for key events. If the system refuses the tap, the recording goes on without them.
public final class DisplayCaptureSource: CaptureSource {
    public struct Configuration: Sendable {
        /// The display to record, or `nil` for the main display.
        public var displayID: CGDirectDisplayID?
        /// The part of the display to record, in points from its bottom-left corner as
        /// AppKit gives it, or `nil` for all of it. At least 64 by 64 points, on the display.
        public var area: CGRect?
        /// The most frames to capture in a second. Pointer moves and scrolls are delivered
        /// at most this often too.
        public var framesPerSecond: Int

        public init(displayID: CGDirectDisplayID? = nil, area: CGRect? = nil, framesPerSecond: Int = 60) {
            self.displayID = displayID
            self.area = area
            self.framesPerSecond = framesPerSecond
        }
    }

    public static let framesPerSecondRange = 1...240
    /// Frames the system may have out at once: the first until it is read, one waiting to
    /// be read, the newest one kept to repeat, and those the encoder holds. With all of them
    /// out, the system sends no more frames until one comes back, so this is also the limit
    /// on frames in flight.
    static let framesInFlight = 6

    typealias StreamMaker = @Sendable (Configuration, StreamOutput) async throws(CaptureError) -> any CaptureStream

    public let configuration: Configuration
    private let makeStream: StreamMaker
    private let state = Mutex(State())

    private struct State {
        var recording = 0
        var isStarting = false
        /// `stop()` was called, or the samples ended, while the recording was starting and
        /// had no stream yet.
        var stopWasAsked = false
        var session: Session?
    }

    /// One running recording. A stream is not Sendable. It is started once. A stop while it
    /// is starting can ask it to stop from another task during the start; `start()` then
    /// asks again once the start is over, so a stream is never left running.
    private struct Session: @unchecked Sendable {
        let recording: Int
        let stream: any CaptureStream
        let output: StreamOutput
    }

    public convenience init(_ configuration: Configuration = Configuration()) throws(CaptureError) {
        try self.init(configuration) { configuration, output async throws(CaptureError) in
            try await DisplayCaptureSource.makeScreenStream(configuration, output: output)
        }
    }

    init(_ configuration: Configuration, makeStream: @escaping StreamMaker) throws(CaptureError) {
        guard Self.framesPerSecondRange.contains(configuration.framesPerSecond) else {
            throw .invalidConfiguration("frame rate must be 1 to 240 frames per second")
        }
        self.configuration = configuration
        self.makeStream = makeStream
    }

    public func start() async throws(CaptureError) -> LiveSamples {
        let recording = state.withLock { state -> Int? in
            guard !state.isStarting, state.session == nil else { return nil }
            state.isStarting = true
            state.stopWasAsked = false
            state.recording += 1
            return state.recording
        }
        guard let recording else { throw .alreadyRunning }
        // The channel holds this source until the samples end, so a recording outlives a
        // caller that only keeps the samples.
        let pointer = PointerSlot()
        let channel = SampleChannel { [self] in
            pointer.end()
            end(recording)
        }
        let output = StreamOutput(channel: channel, pointer: pointer)
        do throws(CaptureError) {
            let stream = try await makeStream(configuration, output)
            let session = Session(recording: recording, stream: stream, output: output)
            let stopWasAsked = state.withLock { state -> Bool in
                if state.stopWasAsked {
                    state.isStarting = false
                } else {
                    state.session = session
                }
                return state.stopWasAsked
            }
            // Stopped before there was a stream: it is never started, and the samples are empty.
            guard !stopWasAsked else {
                channel.stop()
                return LiveSamples(channel)
            }
            do {
                try await stream.startCapture()
            } catch {
                throw Self.captureError(for: error)
            }
            // The samples can end while the stream is still starting. It is stopped here
            // then, because the stop sent at that moment came before it was running.
            let ended = state.withLock { state -> Bool in
                state.isStarting = false
                return state.session?.recording != recording
            }
            if ended { try? await stream.stopCapture() }
        } catch {
            pointer.end()
            state.withLock { state in
                state.isStarting = false
                if state.session?.recording == recording { state.session = nil }
            }
            throw error
        }
        return LiveSamples(channel)
    }

    public func stop() async {
        let session = state.withLock { state -> Session? in
            if state.isStarting, state.session == nil { state.stopWasAsked = true }
            return state.session
        }
        session?.output.stop()
    }

    /// Called once by a recording's channel when its samples end, for any reason.
    private func end(_ recording: Int) {
        let session = state.withLock { state -> Session? in
            guard let session = state.session, session.recording == recording else {
                // Ended before `start()` stored its stream: the stream must not be started.
                if state.isStarting, state.recording == recording { state.stopWasAsked = true }
                return nil
            }
            state.session = nil
            return session
        }
        guard let session else { return }
        Task.detached { try? await session.stream.stopCapture() }
    }

    private static func makeScreenStream(
        _ configuration: Configuration, output: StreamOutput
    ) async throws(CaptureError) -> SCStream {
        let content: SCShareableContent
        do {
            // Every app is asked for, on screen or not: this process may have no window
            // showing yet, and its later windows must still be left out.
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            // Without the permission the system gives different errors in different versions.
            throw CGPreflightScreenCaptureAccess() ? captureError(for: error) : .permissionDenied
        }
        let wanted = configuration.displayID ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == wanted }) else {
            throw .sourceUnavailable("the display is not connected")
        }
        let filter = SCContentFilter(
            display: display, excludingApplications: try ownApplications(among: content.applications),
            exceptingWindows: [])
        let scale = Double(filter.pointPixelScale)
        let region = try CaptureRegion(display: filter.contentRect.size, scale: scale, area: configuration.area)
        let settings = SCStreamConfiguration()
        if let area = region.sourceRect { settings.sourceRect = area }
        settings.width = region.width
        settings.height = region.height
        settings.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(configuration.framesPerSecond))
        settings.showsCursor = false
        settings.queueDepth = framesInFlight
        // The encoder's own format, so frames go to it without a conversion.
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(filter: filter, configuration: settings, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        } catch {
            throw captureError(for: error)
        }
        // Pointer positions count from the recorded part's top left, which moves with the
        // display if it moves on the global grid.
        let id = display.displayID
        let offset = region.offset
        let origin: @Sendable () -> CGPoint = {
            let bounds = CGDisplayBounds(id)
            return CGPoint(x: bounds.minX + offset.x, y: bounds.minY + offset.y)
        }
        let start = origin()
        output.recordPointer(
            PointerTracker.Mapping(
                originX: Double(start.x), originY: Double(start.y), scale: scale,
                width: Double(region.width), height: Double(region.height)),
            origin: origin,
            interval: MediaTime(nanoseconds: 1_000_000_000 / Int64(configuration.framesPerSecond)))
        return stream
    }

    /// This process, as the application the filter leaves out, so its windows are never
    /// recorded, including ones it opens after the start. The system lists a process only
    /// while it has a window, and nothing else names it: asking for this process's own
    /// content returns other apps. So a process with no window cannot be left out, and
    /// the recording does not start. ClipCut records from its toolbar, which is a window.
    static func ownApplications(
        among apps: [SCRunningApplication], process own: pid_t = ProcessInfo.processInfo.processIdentifier
    ) throws(CaptureError) -> [SCRunningApplication] {
        guard let app = apps.first(where: { $0.processID == own }) else {
            throw .ownWindowsNotHidden
        }
        return [app]
    }

    /// Video with halved colour resolution needs an even number of pixels each way.
    static func evenPixels(_ length: Double) -> Int {
        CaptureRegion.evenPixels(length)
    }

    /// An error's text can name a window or an app, so only its domain and code are kept.
    static func captureError(for error: any Error) -> CaptureError {
        if let error = error as? SCStreamError, error.code == .userDeclined { return .permissionDenied }
        let error = error as NSError
        return .interrupted("\(error.domain) error \(error.code)")
    }

    /// Receives a stream's frames, on a queue of its own, and puts them in the channel.
    final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
        let channel: SampleChannel
        let pointer: PointerSlot
        let clock = RecordingClock()
        let queue = DispatchQueue(label: "io.github.clipcut-app.display-capture", qos: .userInteractive)

        init(channel: SampleChannel, pointer: PointerSlot = PointerSlot()) {
            self.channel = channel
            self.pointer = pointer
        }

        /// Starts offering pointer events to the channel, on this output's clock.
        func recordPointer(
            _ mapping: PointerTracker.Mapping, origin: @escaping @Sendable () -> CGPoint, interval: MediaTime
        ) {
            pointer.start { [channel, clock] in
                PointerTap.start(mapping: mapping, origin: origin, interval: interval, clock: clock) {
                    channel.offer($0)
                }
            }
        }

        /// How far ahead of the present a frame's time may be. Frames are timed by when they
        /// are shown, which can be a little after they arrive.
        static let longestLead: Int64 = 1_000_000_000

        static func now() -> Int64 {
            nanoseconds(CMClockGetTime(CMClockGetHostTimeClock()))
        }

        /// Ends the samples, with the newest picture once more at this moment.
        func stop() {
            channel.stop(at: clock.time(at: Self.now()))
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, buffer.isValid, buffer.presentationTimeStamp.isNumeric else { return }
            receive(
                Self.status(of: buffer), at: Self.nanoseconds(buffer.presentationTimeStamp),
                picture: buffer.imageBuffer)
        }

        /// A complete frame is offered to the reader. An idle one means the picture has not
        /// changed, and is a chance to deliver the newest picture again.
        ///
        /// A frame timed well ahead of the present is left out: every later frame would
        /// count as earlier than it, and be left out in its place.
        func receive(_ status: SCFrameStatus?, at nanoseconds: Int64, picture: CVPixelBuffer?) {
            guard nanoseconds <= Self.now().addingReportingOverflow(Self.longestLead).partialValue else { return }
            switch status {
            case .complete:
                guard let picture else { return }
                channel.offer(CaptureFrame(time: clock.frameTime(at: nanoseconds), pixelBuffer: picture))
            case .idle:
                if let time = clock.time(at: nanoseconds) { channel.repeatNewestFrame(at: time) }
            default:
                break
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            stopped(with: error)
        }

        /// A stream stopped from the system's own controls was stopped by the user, so the
        /// samples end as they do after `stop()`. Anything else is a failure.
        func stopped(with error: any Error) {
            if let error = error as? SCStreamError, error.code == .userStopped {
                stop()
            } else {
                channel.fail(DisplayCaptureSource.captureError(for: error))
            }
        }

        static func status(of buffer: CMSampleBuffer) -> SCFrameStatus? {
            let all = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
            guard let first = (all as? [[SCStreamFrameInfo: Any]])?.first, let raw = first[.status] as? Int
            else { return nil }
            return SCFrameStatus(rawValue: raw)
        }

        static func nanoseconds(_ time: CMTime) -> Int64 {
            CMTimeConvertScale(time, timescale: 1_000_000_000, method: .default).value
        }
    }
}
