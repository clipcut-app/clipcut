import ClipCutCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization
import os

/// Counts only, never what was recorded or where it is saved.
let captureLog = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "capture")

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
/// a cursor drawn again later. That needs no permission beyond Screen Recording, and no key
/// event is ever asked for.
public final class DisplayCaptureSource: CaptureSource {
    /// One window, named by its number and the process that owns it. The window server can
    /// give a closed window's number to a new window of another app, so both must match.
    public struct Window: Equatable, Sendable {
        public var id: CGWindowID
        public var processID: pid_t

        public init(id: CGWindowID, processID: pid_t) {
            self.id = id
            self.processID = processID
        }
    }

    public struct Configuration: Sendable {
        /// The display to record, or `nil` for the main display.
        public var displayID: CGDirectDisplayID?
        /// The part of the display to record, in points from its bottom-left corner as
        /// AppKit gives it, or `nil` for all of it. At least 64 by 64 points, on the display.
        public var area: CGRect?
        /// A window to record instead of a display: only that window, following it as it
        /// moves, with whatever is in front of it left out.
        public var window: Window?
        /// The most frames to capture in a second. Pointer moves and scrolls are delivered
        /// at most this often too.
        public var framesPerSecond: Int
        /// Leaves out the icons on the desktop and keeps the desktop picture. Only the
        /// recording changes, never the screen. A window recording has no desktop in it.
        public var hidesDesktopIcons: Bool
        /// ClipCut never records its own windows. Only tests that film a window of their own
        /// turn this on.
        var allowsOwnWindow = false
        /// How long a frame of a window that isn't right can be held back, in nanoseconds. A test
        /// that checks every frame sets it, since a busy Mac can take longer to answer.
        var longestHold = WindowCut.longestHold

        public init(
            displayID: CGDirectDisplayID? = nil, area: CGRect? = nil, window: Window? = nil,
            framesPerSecond: Int = 60, hidesDesktopIcons: Bool = false
        ) {
            self.displayID = displayID
            self.area = area
            self.window = window
            self.framesPerSecond = framesPerSecond
            self.hidesDesktopIcons = hidesDesktopIcons
        }
    }

    /// Starts a stream, and waits for that as long as the system may take. Nil when it took
    /// longer; the start then goes on by itself. Tests decide themselves when that is.
    typealias StartWait = @Sendable (_ start: @escaping @Sendable () async -> Started) async -> Started?
    typealias Started = Result<Void, CaptureError>

    /// How long the system has to start a stream. It takes well under a second. By now the
    /// screen has been read once, so none of its questions is still open.
    static let startLimit = Duration.seconds(10)

    public static let framesPerSecondRange = 1...240
    /// Frames the system may have out at once: the first until it is read, one waiting to
    /// be read, the newest one kept to repeat, the last one the encoder was too busy for, and
    /// those the encoder holds. With all of them out, the system sends no more frames until
    /// one comes back, so this is also the limit on frames in flight.
    static let framesInFlight = 6

    typealias StreamMaker = @Sendable (Configuration, StreamOutput) async throws(CaptureError) -> any CaptureStream

    public let configuration: Configuration
    private let makeStream: StreamMaker
    private let waitForStart: StartWait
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

    init(
        _ configuration: Configuration,
        waitForStart: @escaping StartWait = { await Limited.run(for: DisplayCaptureSource.startLimit, $0) },
        makeStream: @escaping StreamMaker
    ) throws(CaptureError) {
        guard Self.framesPerSecondRange.contains(configuration.framesPerSecond) else {
            throw .invalidConfiguration("frame rate must be 1 to 240 frames per second")
        }
        self.configuration = configuration
        self.makeStream = makeStream
        self.waitForStart = waitForStart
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
        let watch = WindowWatch()
        let icons = DesktopIconWatch()
        let first = FirstPictureWatch()
        let cut = WindowCut(longestHold: configuration.longestHold)
        let channel = SampleChannel { [self] in
            pointer.end()
            watch.end()
            icons.end()
            first.end()
            cut.end()
            end(recording)
        }
        let output = StreamOutput(
            channel: channel, pointer: pointer, watch: watch, icons: icons, first: first, cut: cut)
        let started = await waitForStart { () async -> Started in
            do throws(CaptureError) { return .success(try await self.start(recording, output)) } catch {
                return .failure(error)
            }
        }
        switch started {
        case .success: return LiveSamples(channel)
        case .failure(let error):
            pointer.end()
            watch.end()
            icons.end()
            first.end()
            cut.end()
            state.withLock { state in
                state.isStarting = false
                if state.session?.recording == recording { state.session = nil }
            }
            throw error
        case nil:
            giveUp(recording)
            // Ends the pointer and the watches too.
            channel.stop()
            throw .interrupted("the system did not start the capture in time")
        }
    }

    /// Makes the stream of the start numbered `recording` and starts it. It may go on after
    /// `giveUp`, and then leaves nothing running.
    private func start(_ recording: Int, _ output: StreamOutput) async throws(CaptureError) {
        let stream = try await makeStream(configuration, output)
        let session = Session(recording: recording, stream: stream, output: output)
        let goesOn = state.withLock { state -> Bool in
            guard state.isStarting, state.recording == recording else { return false }
            if state.stopWasAsked {
                state.isStarting = false
            } else {
                state.session = session
            }
            return !state.stopWasAsked
        }
        // Stopped before there was a stream: it is never started, and the samples are empty.
        guard goesOn else { return output.channel.stop() }
        do {
            try await stream.startCapture()
        } catch {
            throw Self.captureError(for: error)
        }
        // The samples can end while the stream is still starting. It is stopped here
        // then, because the stop sent at that moment came before it was running.
        let ended = state.withLock { state -> Bool in
            guard state.isStarting, state.recording == recording else { return true }
            state.isStarting = false
            return state.session?.recording != recording
        }
        guard !ended else {
            try? await stream.stopCapture()
            return
        }
        output.awaitPicture()
    }

    /// The system did not answer in time, and the source is free again. The stream is asked to
    /// stop now, since it may be running with only the answer lost, and again by the start
    /// that waits for it, should that answer come after all.
    private func giveUp(_ recording: Int) {
        let session = state.withLock { state -> Session? in
            guard state.recording == recording else { return nil }
            defer {
                state.isStarting = false
                state.session = nil
            }
            return state.session
        }
        if let session { Task.detached { try? await session.stream.stopCapture() } }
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
        session.output.forgetKeptPicture()
        let odd = session.output.cut.oddFrames
        captureLog.notice(
            "\(session.output.channel.counts.description, privacy: .public), \(odd) not just of the window")
        Task.detached { try? await session.stream.stopCapture() }
    }

    /// `iconWindows` gives the windows with the desktop's icons that are open now. Tests put
    /// other windows in their place.
    static func makeScreenStream(
        _ configuration: Configuration, output: StreamOutput,
        iconWindows: @escaping @Sendable () -> Set<CGWindowID> = DesktopIconWatch.openWindows
    ) async throws(CaptureError) -> SCStream {
        let content = try await shareableContent()
        if let window = configuration.window {
            return try makeWindowStream(window, in: content, configuration, output: output)
        }
        let wanted = configuration.displayID ?? CGMainDisplayID()
        let icons = configuration.hidesDesktopIcons ? iconWindows() : []
        let (filter, leftOut) = try displayFilter(wanted, leavingOut: icons, in: content)
        let scale = Double(filter.pointPixelScale)
        output.pixelsPerPoint.withLock { $0 = scale }
        let region = try CaptureRegion(display: filter.contentRect.size, scale: scale, area: configuration.area)
        let settings = streamSettings(width: region.width, height: region.height, configuration)
        if let area = region.sourceRect { settings.sourceRect = area }
        let stream = SCStream(filter: filter, configuration: settings, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        } catch {
            throw captureError(for: error)
        }
        let isAwake: FirstPictureWatch.CanShow = { CGDisplayIsAsleep(wanted) == 0 }
        output.first.prepare(canShow: isAwake, ask: screenshot(filter, settings, for: output))
        // Pointer positions count from the recorded part's top left, which moves with the
        // display if it moves on the global grid.
        let offset = region.offset
        let placement: @Sendable () -> PointerPlacement? = {
            let bounds = CGDisplayBounds(wanted)
            return PointerPlacement(
                originX: Double(bounds.minX + offset.x), originY: Double(bounds.minY + offset.y), scale: scale)
        }
        output.recordPointer(placement, width: region.width, height: region.height, configuration)
        if configuration.hidesDesktopIcons {
            // A stream takes a new filter from any thread, and refuses it unless it is running.
            nonisolated(unsafe) let running = stream
            nonisolated(unsafe) let settings = settings
            output.icons.start(leftOut: leftOut, open: iconWindows) { icons, before in
                let content = try await shareableContent()
                // Given up if this took too long, so that it doesn't undo a later update.
                try Task.checkCancellation()
                let (filter, leftOut) = try displayFilter(wanted, leavingOut: icons, in: content)
                if leftOut != before {
                    // A first picture that is still asked for leaves the same icons out, and one
                    // taken with the old filter no longer counts.
                    output.first.prepare(canShow: isAwake, ask: screenshot(filter, settings, for: output))
                    try await running.updateContentFilter(filter)
                    // The icons are in the recording until the stream's next picture. On a busy
                    // Mac the system can lose the one it owes for the change.
                    output.awaitPicture(from: StreamOutput.now() + StreamOutput.settling)
                }
                return leftOut
            }
        }
        return stream
    }

    /// Every app and window, on screen or not: this process may have no window showing yet,
    /// and its later windows must still be left out.
    private static func shareableContent() async throws(CaptureError) -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            // Without the permission the system gives different errors in different versions.
            throw CGPreflightScreenCaptureAccess() ? captureError(for: error) : .permissionDenied
        }
    }

    /// Everything on a display but this process's windows and those numbered in `windows`,
    /// and which of these the system listed, so are left out.
    private static func displayFilter(
        _ id: CGDirectDisplayID, leavingOut windows: Set<CGWindowID>, in content: SCShareableContent
    ) throws(CaptureError) -> (SCContentFilter, leftOut: Set<CGWindowID>) {
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw .sourceUnavailable("the display is not connected")
        }
        let leftOut = content.windows.filter { windows.contains($0.windowID) }
        // A window listed as an exception whose app is not left out is left out itself.
        let filter = SCContentFilter(
            display: display, excludingApplications: try ownApplications(among: content.applications),
            exceptingWindows: leftOut)
        return (filter, Set(leftOut.map(\.windowID)))
    }

    /// Records one window, wherever it moves. The recording keeps the window's size in pixels
    /// at the start; a window made bigger or smaller later is scaled to fit it, top left.
    /// Of a sheet or another attached window that reaches past its edge, only the part inside
    /// is recorded.
    ///
    /// A window closed by hiding it rather than letting it go is still open to the system,
    /// as a minimised one or one on another Space is, so the recording goes on until Stop.
    private static func makeWindowStream(
        _ chosen: Window, in content: SCShareableContent, _ configuration: Configuration,
        output: StreamOutput
    ) throws(CaptureError) -> SCStream {
        guard chosen.processID != ProcessInfo.processInfo.processIdentifier || configuration.allowsOwnWindow else {
            throw .invalidConfiguration("ClipCut's own windows are not recorded")
        }
        // A window with the chosen number that another process owns now is not the one
        // chosen, and is never filmed.
        guard
            let window = content.windows.first(where: {
                $0.windowID == chosen.id && $0.owningApplication?.processID == chosen.processID
            })
        else {
            throw .sourceUnavailable("the window is not open")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = Double(filter.pointPixelScale)
        output.pixelsPerPoint.withLock { $0 = scale }
        let region = try CaptureRegion(display: filter.contentRect.size, scale: scale, area: nil)
        let settings = { @Sendable (part: CGRect?) in
            let settings = streamSettings(width: region.width, height: region.height, configuration)
            // Up as well as down. Down is what a stream does by itself, and it keeps the shape.
            settings.scalesToFit = true
            settings.sourceRect = part ?? .zero
            return settings
        }
        let stream = SCStream(filter: filter, configuration: settings(nil), delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        } catch {
            throw captureError(for: error)
        }
        let canShow: FirstPictureWatch.CanShow = {
            windowState(chosen).map { $0.isOnScreen && isOnAwakeDisplay($0.bounds) } ?? false
        }
        output.first.prepare(canShow: canShow, ask: screenshot(filter, settings(nil), for: output))
        cut(stream, to: chosen, filter, settings, canShow: canShow, output: output)
        output.watch.start(window: chosen, queue: output.queue) { [channel = output.channel] in
            channel.fail(.sourceUnavailable("the window closed"))
        }
        // Pointer positions count from the window's picture, wherever it is now and at
        // whatever size.
        // Over a window that is minimised, on another Space or closed, the pointer is
        // outside. Over a part another window covers, it counts as inside.
        let (width, height) = (region.width, region.height)
        let reader = WindowPlacement(window: chosen, width: width, height: height)
        output.recordPointer({ reader.current() }, width: width, height: height, configuration)
        return stream
    }

    /// Has the stream keep the window's own size and place while something attached to it
    /// reaches past its edge.
    private static func cut(
        _ stream: SCStream, to window: Window, _ filter: SCContentFilter,
        _ settings: @escaping @Sendable (CGRect?) -> SCStreamConfiguration,
        canShow: @escaping FirstPictureWatch.CanShow, output: StreamOutput
    ) {
        // A stream takes new settings from any thread, and refuses them unless it is running.
        nonisolated(unsafe) let running = stream
        nonisolated(unsafe) let filter = filter
        output.cut.start(see: { WindowCut.look(at: window) }) { [weak output] part in
            guard let output else { return }
            // A picture asked for earlier shows another part. Not in the task, which can be late.
            output.first.prepare(canShow: canShow, ask: screenshot(filter, settings(part), for: output))
            Task.detached {
                // On a busy Mac an answer can fail to come at all.
                let updated = await Limited.run(for: DesktopIconWatch.updateLimit) {
                    (try? await running.updateConfiguration(settings(part))) != nil
                }
                let refused = updated != true
                let now = StreamOutput.now()
                let filmed = output.cut.answered(at: now, refused: refused)
                if refused {
                    output.first.prepare(canShow: canShow, ask: screenshot(filter, settings(filmed), for: output))
                }
                // The last frame can have been held back, and a still window sends no other.
                output.awaitPicture(from: now + WindowCut.settling)
            }
        }
    }

    /// A window's bounds in global points from the main display's top left, or `nil` once
    /// it has closed or its number belongs to another process's window. Reads only the
    /// bounds and the owner.
    public static func windowBounds(_ window: Window) -> CGRect? {
        windowState(window)?.bounds
    }

    /// A window's bounds, and whether it is on screen now: not minimised, hidden or on
    /// another Space. `nil` as for `windowBounds`.
    static func windowState(_ window: Window) -> (bounds: CGRect, isOnScreen: Bool)? {
        guard
            let info = windowInfo(window.id).first(where: {
                ($0[kCGWindowNumber as String] as? CGWindowID) == window.id
            }),
            (info[kCGWindowOwnerPID as String] as? pid_t) == window.processID,
            let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        else { return nil }
        return (bounds, (info[kCGWindowIsOnscreen as String] as? Bool) ?? false)
    }

    /// Whether a display that shows part of these bounds is awake. Also true if none shows any:
    /// a window is filmed wherever it is.
    static func isOnAwakeDisplay(_ bounds: CGRect) -> Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetDisplaysWithRect(bounds, UInt32(displays.count), &displays, &count) == .success, count > 0
        else { return true }
        return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
    }

    /// What the window server says of one window: one entry, or none once it has closed.
    /// Never the whole list, which grows with every window that is open.
    static func windowInfo(_ id: CGWindowID) -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
    }

    /// The stream settings every recording shares.
    private static func streamSettings(width: Int, height: Int, _ configuration: Configuration) -> SCStreamConfiguration
    {
        let settings = SCStreamConfiguration()
        settings.width = width
        settings.height = height
        settings.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(configuration.framesPerSecond))
        settings.showsCursor = false
        settings.queueDepth = framesInFlight
        // The encoder's own format, so frames go to it without a conversion.
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.colorSpaceName = CGColorSpace.sRGB
        return settings
    }

    /// Takes a picture of just what a stream with this filter and these settings records, for
    /// an output that has none. Of a display it often makes the system send the stream's own
    /// picture too, but not of a window.
    private static func screenshot(
        _ filter: SCContentFilter, _ settings: SCStreamConfiguration, for output: StreamOutput
    ) -> FirstPictureWatch.Ask {
        // Neither is changed once the stream is made.
        nonisolated(unsafe) let filter = filter
        nonisolated(unsafe) let settings = settings
        return { isCurrent in
            let asked = StreamOutput.now()
            WindowCut.log("SHOT asked, part \(settings.sourceRect)")
            let shot = try? await SCScreenshotManager.captureSampleBuffer(
                contentFilter: filter, configuration: settings)
            // A picture of another size or format would end the recording at the stream's next one.
            guard let picture = shot?.imageBuffer, CVPixelBufferGetWidth(picture) == settings.width,
                CVPixelBufferGetHeight(picture) == settings.height,
                CVPixelBufferGetPixelFormatType(picture) == settings.pixelFormat
            else { return }
            WindowCut.log(
                "SHOT arrived, asked \(WindowCut.ms(asked)), part \(settings.sourceRect) current=\(isCurrent()) "
                    + "\(Unmanaged.passUnretained(picture).toOpaque())")
            output.receiveFirst(picture, askedAt: asked, isCurrent: isCurrent)
        }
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
        let watch: WindowWatch
        let icons: DesktopIconWatch
        let first: FirstPictureWatch
        let cut: WindowCut
        let clock = RecordingClock()
        /// Set once, before the stream starts. It stays as it was if a display's resolution
        /// changes or a window moves to another display.
        let pixelsPerPoint = Mutex<Double?>(nil)
        /// Whether the stream has sent anything, if only that nothing has changed. On a very
        /// busy Mac one can start and then never send a thing, not even once the screen moves.
        /// Until then, the first picture that was asked for is kept here.
        private let silence = Mutex<(isOver: Bool, taken: Taken?)>((false, nil))

        private struct Taken {
            let frame: CaptureFrame
            let nanoseconds: Int64
            let isCurrent: @Sendable () -> Bool
        }
        /// From when on every picture shows the last change to what is filmed.
        let changedAt = Mutex<Int64?>(nil)
        /// Pictures from before a change can still arrive after it, timed about 30 ms ahead. On a
        /// still screen the one that shows it is too early to count too, so one is asked for.
        static let settling: Int64 = 100_000_000
        let queue = DispatchQueue(label: "io.github.clipcut-app.display-capture", qos: .userInteractive)

        init(
            channel: SampleChannel, pointer: PointerSlot = PointerSlot(), watch: WindowWatch = WindowWatch(),
            icons: DesktopIconWatch = DesktopIconWatch(), first: FirstPictureWatch = FirstPictureWatch(),
            cut: WindowCut = WindowCut()
        ) {
            self.channel = channel
            self.pointer = pointer
            self.watch = watch
            self.icons = icons
            self.first = first
            self.cut = cut
        }

        /// Starts offering pointer events to the channel, on this output's clock.
        /// Listens to the pointer for frames `width` by `height` pixels whose picture is where
        /// `placement` says. With no placement at the start, the recording has no pointer.
        func recordPointer(
            _ placement: @escaping @Sendable () -> PointerPlacement?, width: Int, height: Int,
            _ configuration: Configuration
        ) {
            guard let start = placement() else { return }
            let mapping = PointerTracker.Mapping(
                originX: start.originX, originY: start.originY, scale: start.scale,
                width: Double(width), height: Double(height))
            let interval = MediaTime(nanoseconds: 1_000_000_000 / Int64(configuration.framesPerSecond))
            pointer.start { [channel, clock] in
                PointerListener.start(mapping: mapping, placement: placement, interval: interval, clock: clock) {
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
            if type == .screen { receive(buffer) }
        }

        /// A sample that can't be used still shows that the stream is alive.
        func receive(_ buffer: CMSampleBuffer) {
            guard buffer.isValid, buffer.presentationTimeStamp.isNumeric else { return endSilence() }
            let nanoseconds = Self.nanoseconds(buffer.presentationTimeStamp)
            let status = Self.status(of: buffer)
            if status == .complete {
                let all = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                let info = (all as? [[SCStreamFrameInfo: Any]])?.first
                WindowCut.log(
                    "SAMPLE \(WindowCut.ms(nanoseconds)) size=\(WindowCut.filmedSize(of: buffer).map { "\($0)" } ?? "NONE") "
                        + "content=\(info?[.contentRect] ?? "-") scale=\(info?[.contentScale] ?? "-") "
                        + "\(buffer.imageBuffer.map { "\(Unmanaged.passUnretained($0).toOpaque())" } ?? "no picture")"
                        .replacingOccurrences(of: "\n", with: " "))
            }
            if status == .complete, let filmed = WindowCut.filmedSize(of: buffer), !cut.takes(filmed, at: nanoseconds) {
                // The picture from before stays.
                return receive(.idle, at: nanoseconds, picture: nil)
            }
            if status == .idle { cut.idled(at: nanoseconds) }
            receive(status, at: nanoseconds, picture: buffer.imageBuffer)
        }

        /// A complete frame is offered to the reader. An idle one means the picture has not
        /// changed, and is a chance to deliver the newest picture again.
        ///
        /// A frame timed well ahead of the present is left out: every later frame would
        /// count as earlier than it, and be left out in its place.
        func receive(_ status: SCFrameStatus?, at nanoseconds: Int64, picture: CVPixelBuffer?) {
            endSilence(withPictureAt: status == .complete && picture != nil ? nanoseconds : nil)
            guard nanoseconds <= Self.now().addingReportingOverflow(Self.longestLead).partialValue else { return }
            switch status {
            case .complete:
                guard let picture else { return }
                RecordedColors.name(on: picture)
                channel.offer(
                    CaptureFrame(
                        time: clock.frameTime(at: nanoseconds), pixelBuffer: picture,
                        pixelsPerPoint: pixelsPerPoint.withLock { $0 }))
            case .idle:
                if let time = clock.time(at: nanoseconds) { channel.repeatNewestFrame(at: time) }
            default:
                break
            }
        }

        /// The stream has sent something. The picture that was kept until then is the start of the
        /// recording, unless the stream has an earlier one.
        private func endSilence(withPictureAt nanoseconds: Int64? = nil) {
            let taken = silence.withLock { silence in
                defer { silence = (true, nil) }
                return silence.taken
            }
            guard let taken else { return }
            if let nanoseconds, nanoseconds <= taken.nanoseconds { return }
            use(taken)
        }

        var isKeepingPicture: Bool { silence.withLock { $0.taken != nil } }

        /// Once the recording is over. A silent stream may never answer that it has stopped, and
        /// it would hold a picture of the screen until then.
        func forgetKeptPicture() {
            silence.withLock { $0.taken = nil }
        }

        /// Has a picture asked for if the stream doesn't send one by itself: its first, or the
        /// first from `nanoseconds` on. A recording that has none at all by the last look ends;
        /// one that has goes on, and so do the looks, ten times slower.
        func awaitPicture(from nanoseconds: Int64? = nil, pace: Int = 1) {
            if let nanoseconds { changedAt.withLock { $0 = nanoseconds } }
            first.start(pace: pace, hasPicture: { [self] in hasPicture }) { [self] in
                channel.failWithNoPicture(.interrupted("the system sent no picture"))
                awaitPicture(pace: 10)
            }
        }

        /// Whether the picture `awaitPicture` waits for has come.
        private var hasPicture: Bool {
            guard let changed = changedAt.withLock({ $0 }) else { return channel.hasPicture }
            return clock.time(at: changed).map { channel.hasPicture(from: $0) } ?? false
        }

        /// Takes a picture that was asked for at `nanoseconds`, unless the one that is waited
        /// for has come or it is no longer wanted. It shows that moment or a later one, so
        /// whatever the stream sends for a later change comes after it. On the stream's queue,
        /// so the two never cross.
        ///
        /// While the stream has sent nothing at all the picture is only kept. If the stream stays
        /// silent, the recording would be that one picture for good, with no error; so it ends as
        /// one with no picture.
        func receiveFirst(
            _ picture: CVPixelBuffer, askedAt nanoseconds: Int64, isCurrent: @escaping @Sendable () -> Bool
        ) {
            let taken = Taken(
                frame: CaptureFrame(time: .zero, pixelBuffer: picture), nanoseconds: nanoseconds,
                isCurrent: isCurrent)
            queue.async { [self] in
                let isSilent = silence.withLock { silence in
                    if !silence.isOver, isCurrent(), silence.taken?.isCurrent() != true { silence.taken = taken }
                    return !silence.isOver
                }
                if !isSilent { use(taken) }
            }
        }

        private func use(_ taken: Taken) {
            guard taken.isCurrent(), !hasPicture else { return }
            // It can have been on its way for a while, and the app's windows are as they are now.
            guard cut.takesPicture(at: Self.now()) else { return }
            receive(.complete, at: taken.nanoseconds, picture: taken.frame.pixelBuffer)
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            stopped(with: error)
        }

        /// A stream stopped from the system's own controls was stopped by the user, so the
        /// samples end as they do after `stop()`. A recorded window that closed ends the
        /// stream with "no capture source" a moment before the watch would see it, so that,
        /// or a window the watch finds gone, ends as the watch would. Anything else is a
        /// failure.
        func stopped(with error: any Error) {
            if let error = error as? SCStreamError, error.code == .userStopped {
                stop()
            } else if watch.isWatching,
                (error as NSError).domain == SCStreamErrorDomain && (error as NSError).code == Self.noCaptureSource
                    || watch.windowHasGone
            {
                watch.end()
                channel.fail(.sourceUnavailable("the window closed"))
            } else {
                channel.fail(DisplayCaptureSource.captureError(for: error))
            }
        }

        /// `SCStreamError` code -3815: the window or display being filmed went away.
        static let noCaptureSource = -3815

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

/// While a window is recorded, checks twice a second that it is still open, and says so
/// once when it has closed: ScreenCaptureKit may only stop sending frames.
final class WindowWatch: Sendable {
    private struct State {
        var hasEnded = false
        var timer: DispatchSourceTimer?
        var window: DisplayCaptureSource.Window?
    }

    private let state = Mutex(State())

    /// Whether a window is recorded.
    var isWatching: Bool { state.withLock { $0.window != nil } }

    /// Whether the recorded window has closed, or its number belongs to another process now.
    var windowHasGone: Bool {
        guard let window = state.withLock({ $0.window }) else { return false }
        return DisplayCaptureSource.windowBounds(window) == nil
    }

    /// Does nothing once the recording has ended. A timer is made only to be started: one
    /// let go of before it starts stops the process.
    func start(window: DisplayCaptureSource.Window, queue: DispatchQueue, closed: @escaping @Sendable () -> Void) {
        state.withLock { state in
            guard !state.hasEnded else { return }
            state.window = window
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
            timer.setEventHandler { [self] in
                guard DisplayCaptureSource.windowBounds(window) == nil else { return }
                end()
                closed()
            }
            state.timer = timer
            timer.resume()
        }
    }

    func end() {
        state.withLock { state in
            state.hasEnded = true
            state.timer?.cancel()
            state.timer = nil
        }
    }
}

/// Where a recorded window's picture is, for pointer positions. The pointer listener asks
/// every few milliseconds; the window server is asked at most ten times a second, so a
/// window being dragged is followed a little behind.
final class WindowPlacement: Sendable {
    private let window: DisplayCaptureSource.Window
    private let width: Int
    private let height: Int
    private let last = Mutex<(at: UInt64, placement: PointerPlacement)?>(nil)
    static let readEvery: UInt64 = 100_000_000

    init(window: DisplayCaptureSource.Window, width: Int, height: Int) {
        self.window = window
        self.width = width
        self.height = height
    }

    func current(now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> PointerPlacement {
        if let last = last.withLock({ $0 }), now &- last.at < Self.readEvery { return last.placement }
        let placement = read()
        last.withLock { $0 = (now, placement) }
        return placement
    }

    private func read() -> PointerPlacement {
        guard let state = DisplayCaptureSource.windowState(window), state.isOnScreen else { return .nothingShown }
        return CaptureRegion.placement(of: state.bounds, width: width, height: height) ?? .nothingShown
    }
}
