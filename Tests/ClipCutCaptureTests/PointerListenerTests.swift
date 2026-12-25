import AppKit
import ClipCutCore
import CoreGraphics
import CoreMedia
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

@Suite(.serialized) struct PointerListenerTests {
    static let everywhere = PointerTracker.Mapping(originX: 0, originY: 0, scale: 1, width: 1e5, height: 1e5)

    @Test func listensForNoKeys() throws {
        #expect(
            PointerListener.eventsOfInterest.isDisjoint(with: [.keyDown, .keyUp, .flagsChanged, .systemDefined]))
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        for type in [CGEventType.keyDown, .keyUp, .flagsChanged] { #expect(PointerListener.input(type, key) == nil) }
    }

    /// macOS would count keys too, if it were asked to.
    @Test func countsPressesOfMouseButtonsOnly() {
        #expect(PointerListener.countedPresses.map(\.type) == [.leftMouseDown, .rightMouseDown, .otherMouseDown])
        #expect(PointerListener.countedPresses.map(\.button) == [.left, .right, .other])
    }

    @Test func readsButtonsAndScrolls() throws {
        func mouse(_ type: CGEventType, _ button: CGMouseButton) throws -> PointerTracker.Input? {
            let event = try #require(
                CGEvent(
                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 10.5, y: -20),
                    mouseButton: button))
            return PointerListener.input(type, event)
        }
        #expect(try mouse(.leftMouseDown, .left) == .press(.left, x: 10.5, y: -20))
        #expect(try mouse(.rightMouseUp, .right) == .release(.right, x: 10.5, y: -20))
        #expect(try mouse(.otherMouseDown, .center) == .press(.other, x: 10.5, y: -20))
        // Where the pointer goes is read, not heard.
        #expect(try mouse(.mouseMoved, .left) == nil)
        let scroll = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -3, wheel2: 4, wheel3: 0))
        let input = PointerListener.input(.scrollWheel, scroll)
        guard case .scroll(let dx, let dy, _, _) = input else {
            Issue.record("\(String(describing: input))")
            return
        }
        #expect(dx == 4)
        #expect(dy == -3)
    }

    @Test func readsTheButtonsThatAreDown() {
        #expect(PointerListener.buttons(0).isEmpty)
        #expect(PointerListener.buttons(1) == [.left])
        #expect(PointerListener.buttons(2) == [.right])
        #expect(PointerListener.buttons(1 << 2 | 1 << 4) == [.other])
        #expect(PointerListener.buttons(0b111) == [.left, .right, .other])
    }

    @Test func anEventsOwnTimeIsUsedOnlyIfItCouldBeTrue() {
        let now: Int64 = 100_000_000_000
        #expect(PointerListener.time(of: 99.5, heardAt: now) == 99_500_000_000)
        #expect(PointerListener.time(of: 100, heardAt: now) == now)
        for unlikely in [100.001, 89, 0, -5, .infinity, -.infinity, .nan] as [TimeInterval] {
            #expect(PointerListener.time(of: unlikely, heardAt: now) == nil, "\(unlikely)")
        }
    }

    @Test func theThirdReadIsJustPastTheInterval() {
        for rate in [24, 30, 60, 120, 240] as [Int64] {
            let interval = 1_000_000_000 / rate
            let period = PointerListener.period(for: MediaTime(nanoseconds: interval)).nanoseconds
            #expect(period * 3 > interval && period * 2 < interval, "at \(rate) frames a second")
        }
        #expect(PointerListener.period(for: .zero) == .milliseconds(1))
        #expect(PointerListener.period(for: .milliseconds(1_000)) == .milliseconds(50))
    }

    @Test func anEndedRecordingStartsNoListener() {
        let slot = PointerSlot()
        slot.end()
        slot.start {
            Issue.record("a listener was made")
            return PointerListener.start(
                mapping: Self.everywhere, interval: .milliseconds(16), clock: RecordingClock(), offer: { _ in })
        }
        #expect(!slot.isListening)
    }

    /// Needs a session with a pointer, so it runs with the real-screen tests.
    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func aListenerPlacesTheStillPointerAndStops() async throws {
        await TestApp.start()
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        let heard = Mutex<[InputEvent]>([])
        // The listener asks for the place each time it reads the pointer.
        let reads = Atomic(0)
        let countRead: @Sendable () -> PointerPlacement? = {
            reads.add(1, ordering: .sequentiallyConsistent)
            return nil
        }
        let listener = PointerListener.start(
            mapping: Self.everywhere, placement: countRead, interval: .milliseconds(16), clock: clock
        ) { event in heard.withLock { $0.append(event) } }
        while heard.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
        listener.stop()
        let readAtStop = reads.load(ordering: .sequentiallyConsistent)
        let first = try #require(heard.withLock { $0.first })
        #expect(first.time == .zero)
        if case .move = first.kind {} else { Issue.record("the first event is \(first)") }
        #expect(first.isValid)
        // A read under way at the stop may still finish. After it the pointer is not read,
        // where a listener that went on would read it about 25 times.
        try await Task.sleep(for: .milliseconds(150))
        #expect(reads.load(ordering: .sequentiallyConsistent) <= readAtStop + 1)
    }

    /// The pointer is read about 170 times a second at 60 frames a second.
    @Test(.enabled(if: RealCapture.isAskedFor)) func readingThePointerIsCheap() {
        let clock = ContinuousClock()
        let calls = 1_000
        var each: [Duration] = []
        for _ in 0..<calls {
            each.append(
                clock.measure {
                    _ = PointerListener.pressCounts()
                    _ = PointerListener.read()
                })
        }
        each.sort()
        let mean = each.reduce(.zero, +) / calls
        print("QA pointer read: mean \(mean), median \(each[calls / 2]), 99th percentile \(each[calls * 99 / 100])")
        // Loose, for a busy runner. The printed numbers are the ones to compare.
        #expect(each[calls / 2] < .milliseconds(1))
    }

    /// Clicks and scrolls posted to the system reach the recording, over a window of ClipCut's
    /// own and beside it, each click once. The clicks beside it do without a monitor too.
    /// Posting needs a permission that CI has.
    ///
    /// Monitors only hear events in a running app, and running one here would end the test
    /// process when it stops. So this test runs itself again in a process of its own, which
    /// is the app and leaves what it heard in a file.
    ///
    /// Once in a while macOS hands that process nothing from other apps, though it counts the
    /// scroll. Monitors of the test's own, beside the listener's, tell that from a scroll the
    /// listener lost. Only then is it all done once more, in a new process.
    @Test(.enabled(if: RealCapture.isAskedFor && CGPreflightPostEventAccess()), .timeLimit(.minutes(2)))
    func postedClicksAndScrollsAreHeard() async throws {
        if let path = RealCapture.environment[PostedInput.fileKey] {
            try await PostedInput.run(savingTo: URL(fileURLWithPath: path))
        }
        // Another app's window for the click beside it to land on. A click on the bare desktop
        // makes macOS sweep every window aside, under the tests that look for one meanwhile.
        let other = await PostedInput.otherWindow()
        var takes: [PostedInput.Take]
        do {
            takes = try await PostedInput.runInItsOwnProcess()
            if takes.contains(where: \.wasNeverHandedOver) {
                print("QA pointer, macOS handed over nothing at first:")
                for take in takes {
                    if take.wasNeverHandedOver { Self.show(take) } else { Self.check(take) }
                }
                takes = try await PostedInput.runInItsOwnProcess()
            }
        } catch {
            await other.close()
            throw error
        }
        await other.close()
        for take in takes { Self.check(take) }
    }

    private static func show(_ take: PostedInput.Take) {
        print("QA pointer, \(take.place): \(take.events.map { "\($0.time.nanoseconds / 1_000) us \($0.kind)" })")
        if let missed = take.missed { print("QA pointer, \(take.place), not all heard: \(missed)") }
    }

    private static func check(_ take: PostedInput.Take) {
        show(take)
        var (presses, releases, scrolled) = (0, 0, 0.0)
        for event in take.events {
            switch event.kind {
            case .press(.left, let x, let y):
                presses += 1
                #expect(abs(x - take.x) <= 1 && abs(y - take.y) <= 1, "\(take.place)")
            case .release(.left, _, _): releases += 1
            case .scroll(_, let dy): scrolled += dy
            default: break
            }
        }
        #expect(presses == 2, "\(take.place)")
        #expect(releases == 2, "\(take.place)")
        #expect(scrolled == (take.hasMonitors ? -7 : 0), "\(take.place)")
        #expect(zip(take.events, take.events.dropFirst()).allSatisfy { $0.time <= $1.time })
    }

    /// Stops land at random points of a listener's life, some from two places at once.
    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func listenersStoppedAtAnyMomentEndCleanly() async throws {
        await TestApp.start()
        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        weak var last: PointerListener?
        for round in 0..<150 {
            let listener = PointerListener.start(
                mapping: Self.everywhere, interval: .milliseconds(1), clock: clock, offer: { _ in })
            last = listener
            try await Task.sleep(for: .microseconds(Int.random(in: 0...3_000)))
            if round.isMultiple(of: 3) {
                async let other: Void = Task.detached { listener.stop() }.value
                listener.stop()
                await other
            } else {
                listener.stop()
            }
        }
        // Its monitors are added and removed on the main thread, which other tests can keep
        // busy for seconds. This comes after both in the main thread's queue.
        await MainActor.run {}
        // Nothing holds a stopped listener: its timer and its monitors let it go. One that is
        // still held keeps the test here until its time limit.
        while last != nil { try await Task.sleep(for: .milliseconds(50)) }
    }
}

/// An app of one small window that posts clicks and scrolls and listens for them.
private enum PostedInput {
    /// What was heard while one place was clicked and scrolled.
    struct Take: Codable, Sendable {
        var place: String
        var hasMonitors: Bool
        var x: Double
        var y: Double
        var events: [InputEvent]
        /// What is known of a click or scroll that never came.
        var missed: String?
        /// Whether the test's own monitors didn't hear it either.
        var wasNeverHandedOver = false
    }

    /// Names the file the takes go to, in the process that posts.
    static let fileKey = "CLIPCUT_POSTED_INPUT_FILE"

    static func runInItsOwnProcess() async throws -> [Take] {
        let file = FileManager.default.temporaryDirectory.appending(path: "posted-input-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        // The same test run, with only this test in it.
        var arguments: [String] = []
        var rest = CommandLine.arguments.dropFirst()
        while let argument = rest.popFirst() {
            if argument == "--filter" { _ = rest.popFirst() } else { arguments.append(argument) }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = arguments + ["--filter", "postedClicksAndScrollsAreHeard"]
        var environment = RealCapture.environment.merging([fileKey: file.path]) { $1 }
        // A sanitizer's library must be loaded before the tests that need it, and takes
        // itself out of the environment once it is.
        let images = (0..<_dyld_image_count()).compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
        environment["DYLD_INSERT_LIBRARIES"] = images.first { $0.contains("/libclang_rt.") }
        process.environment = environment
        // Kept out of the log, where its lines would read as this run's own.
        let log = file.appendingPathExtension("log")
        try Data().write(to: log)
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
        // Also when the test's time is up: it would go on clicking under the tests after this one.
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        // It takes about two seconds. The test's own time limit has room for two of these.
        for _ in 0..<900 where process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        if !FileManager.default.fileExists(atPath: file.path) {
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").suffix(30)
            Issue.record("nothing was heard: \(lines.map { "| \($0)" }.joined(separator: "\n"))")
        }
        let takes = try JSONDecoder().decode([Take].self, from: Data(contentsOf: file))
        #expect(takes.count == 3)
        return takes
    }

    /// A window of the process that starts the other one, where that one clicks beside its own.
    @MainActor static func otherWindow() -> NSWindow {
        TestApp.start()
        return grayWindow(x: 160)
    }

    /// 80 points wide and tall, above other windows, its bottom halfway up the screen.
    @MainActor private static func grayWindow(x: Double) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: x, y: NSScreen.screens[0].frame.midY, width: 80, height: 80),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .gray
        window.level = .screenSaver
        window.orderFrontRegardless()
        window.display()
        CATransaction.flush()
        return window
    }

    @MainActor static func run(savingTo file: URL) async throws -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = grayWindow(x: 40)

        let clock = RecordingClock()
        _ = clock.frameTime(at: DisplayCaptureSource.StreamOutput.now())
        let heard = HeardEvents()
        let start: @Sendable (Bool) -> PointerListener = { addsMonitors in
            PointerListener.start(
                mapping: PointerListenerTests.everywhere, interval: MediaTime(nanoseconds: 16_666_666),
                addsMonitors: addsMonitors, clock: clock
            ) { event in
                if case .scroll = event.kind, Fake.isDeaf("macos") || Fake.isDeaf("listener") || Fake.isDeaf("both") { return }
                heard.events.withLock { $0.append(event) }
            }
        }
        let listener = start(true)
        let witness = Witness()
        witness.listen()
        // The listener adds its monitors on the main queue, which stands still once the app
        // runs. This comes after them in it.
        await Task { @MainActor in }.value

        // On the system's global grid, from the main display's top left.
        let y = NSScreen.screens[0].frame.height - window.frame.midY
        let beside = CGPoint(x: 200, y: y)
        let places = [
            ("own window", true, CGPoint(x: 80, y: y)), ("beside it", true, beside),
            ("beside it, no monitors", false, beside),
        ]
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.3)
            var hasLookedCloser = false
            let takes = places.map { place, hasMonitors, point in
                var unheard: PointerListener?
                if !hasMonitors {
                    listener.stop()
                    unheard = start(false)
                    Thread.sleep(forTimeInterval: 0.3)
                }
                heard.events.withLock { $0 = [] }
                witness.forget()
                Fake.place.withLock { $0 = place }
                let scrolls = scrollCount()
                post(at: point)
                // The main thread hands events over late on a busy machine, and what is heard
                // here must not count for the next place. This process is given 45 s, so 8 at
                // most here leaves time to report what was heard if some of it never comes.
                let end = ContinuousClock.now + .seconds(8)
                while !heard.hasBothClicks(andTheScroll: hasMonitors), ContinuousClock.now < end {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                Fake.place.withLock { $0 = "" }
                var missed = heard.hasBothClicks(andTheScroll: hasMonitors) ? nil : whatIsKnown(since: scrolls)
                // Time for a click that is heard twice.
                Thread.sleep(forTimeInterval: 0.3)
                let events = heard.events.withLock { $0 }
                let wasNeverHandedOver =
                    hasMonitors && !HeardEvents.hasBothClicksAndTheScroll(events) && !witness.heardMore(than: events)
                if wasNeverHandedOver, !hasLookedCloser {
                    hasLookedCloser = true
                    missed? += ", \(whatIsHeardNow(by: heard))"
                }
                unheard?.stop()
                return Take(
                    place: place, hasMonitors: hasMonitors, x: point.x, y: point.y, events: events, missed: missed,
                    wasNeverHandedOver: wasNeverHandedOver)
            }
            try? JSONEncoder().encode(takes).write(to: file)
            exit(0)
        }
        app.run()
        exit(1)
    }

    /// Counts what macOS hands over, with monitors like the listener's and nothing after them.
    private final class Witness: Sendable {
        private let counts = Mutex((releases: 0, scrolls: 0))
        @MainActor private var tokens: [Any?] = []

        init() {}

        /// Listens until the process ends.
        @MainActor func listen() {
            tokens = [
                NSEvent.addGlobalMonitorForEvents(matching: PointerListener.eventsOfInterest) { self.count($0) },
                NSEvent.addLocalMonitorForEvents(matching: PointerListener.eventsOfInterest) {
                    self.count($0)
                    return $0
                },
            ]
        }

        private func count(_ event: NSEvent) {
            if Fake.isDeaf("macos") || Fake.isDeaf("both") { return }
            counts.withLock { counts in
                switch event.type {
                case .leftMouseUp: counts.releases += 1
                case .scrollWheel: counts.scrolls += 1
                default: break
                }
            }
        }

        var scrolls: Int { counts.withLock { $0.scrolls } }

        func forget() { counts.withLock { $0 = (0, 0) } }

        /// Whether a click or the scroll came that isn't in `events`: the listener lost it.
        func heardMore(than events: [InputEvent]) -> Bool {
            counts.withLock {
                $0.releases > HeardEvents.releases(in: events) || $0.scrolls > HeardEvents.scrolls(in: events)
            }
        }
    }

    private final class HeardEvents: Sendable {
        let events = Mutex<[InputEvent]>([])

        static func releases(in events: [InputEvent]) -> Int {
            events.count { if case .release = $0.kind { true } else { false } }
        }

        static func scrolls(in events: [InputEvent]) -> Int {
            events.count { if case .scroll = $0.kind { true } else { false } }
        }

        static func hasBothClicksAndTheScroll(_ events: [InputEvent]) -> Bool {
            releases(in: events) >= 2 && scrolls(in: events) > 0
        }

        func hasBothClicks(andTheScroll: Bool) -> Bool {
            events.withLock { events in
                Self.releases(in: events) >= 2 && (Self.scrolls(in: events) > 0 || !andTheScroll)
            }
        }
    }

    private static func scrollCount() -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .scrollWheel)
    }

    /// Once in a while macOS hands a monitor nothing for as long as this test waits. This says
    /// whether macOS took the scroll at all, and whether the main thread was there to be told.
    private static func whatIsKnown(since scrolls: UInt32) -> String {
        let answered = DispatchSemaphore(value: 0)
        let asked = ContinuousClock.now
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { answered.signal() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        let isFree = answered.wait(timeout: .now() + 2) == .success
        let main = isFree ? "answered in \(ContinuousClock.now - asked)" : "gave no answer in 2 s"
        return "macOS counted \(scrollCount() &- scrolls) scrolls, the main thread \(main)"
    }

    /// Whether later scrolls are heard, by the listener and then also by monitors added only now.
    private static func whatIsHeardNow(by heard: HeardEvents) -> String {
        func postThree() {
            for _ in 0..<3 {
                postScroll()
                Thread.sleep(forTimeInterval: 0.2)
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        heard.events.withLock { $0 = [] }
        postThree()
        let later = heard.events.withLock { HeardEvents.scrolls(in: $0) }
        let new = Witness()
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { new.listen() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        Thread.sleep(forTimeInterval: 0.3)
        heard.events.withLock { $0 = [] }
        postThree()
        let last = heard.events.withLock { HeardEvents.scrolls(in: $0) }
        return "of 3 later scrolls the listener heard \(later), of 3 more \(last), and a new monitor \(new.scrolls)"
    }

    /// A click held long enough to be read, one too short to be, and a scroll.
    private static func post(at point: CGPoint) {
        func mouse(_ type: CGEventType) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        for held in [0.06, 0] {
            mouse(.mouseMoved)
            Thread.sleep(forTimeInterval: 0.06)
            mouse(.leftMouseDown)
            if held > 0 { Thread.sleep(forTimeInterval: held) }
            mouse(.leftMouseUp)
            Thread.sleep(forTimeInterval: 0.2)
        }
        postScroll()
    }

    private static func postScroll() {
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -7, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}

/// Trial only.
private enum Fake {
    static let place = Mutex("")
    static func isDeaf(_ kind: String) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let place = place.withLock { $0 }
        guard environment["FAKE"] == kind, place == "beside it" || kind == "both" && place == "own window" else { return false }
        // Only the first process of a test run, or all of them.
        if environment["FAKE_ALWAYS"] != nil { return true }
        let file = "/tmp/fake-\(getppid())"
        let first = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        if first.isEmpty { try? "\(getpid())".write(toFile: file, atomically: true, encoding: .utf8) }
        return first.isEmpty || first == "\(getpid())"
    }
}
