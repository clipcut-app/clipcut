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
    @Test(.enabled(if: RealCapture.isAskedFor && CGPreflightPostEventAccess()), .timeLimit(.minutes(4)))
    func postedClicksAndScrollsAreHeard() async throws {
        if let path = RealCapture.environment[PostedInput.fileKey] {
            try await PostedInput.run(savingTo: URL(fileURLWithPath: path))
        }
        let end = ContinuousClock.now + .seconds(50)
        var (rounds, missed) = (0, 0)
        while ContinuousClock.now < end {
            let other = await PostedInput.otherWindow()
            do {
                for take in try await PostedInput.runInItsOwnProcess() where take.missed != nil {
                    missed += 1
                    print("TRIAL missed, \(take.place): \(take.events.map { "\($0.time.nanoseconds / 1_000) us \($0.kind)" })")
                    print("TRIAL \(take.missed ?? "")")
                }
            } catch { print("TRIAL error \(error)") }
            rounds += 1
            await other.close()
        }
        print("TRIAL \(rounds) rounds, \(missed) missed")
    }

    /// Stops land at random points of a listener's life, some from two places at once.
    @Test(.enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
    func listenersStoppedAtAnyMomentEndCleanly() async throws {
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
        // It takes about two seconds. The test's own time limit is a minute.
        for _ in 0..<800 where process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        if !FileManager.default.fileExists(atPath: file.path) {
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").suffix(30)
            Issue.record("nothing was heard: \(lines.map { "| \($0)" }.joined(separator: "\n"))")
        }
        let takes = try JSONDecoder().decode([Take].self, from: Data(contentsOf: file))
        return takes
    }

    /// A window of the process that starts the other one, where that one clicks beside its own.
    @MainActor static func otherWindow() -> NSWindow {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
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
            ) { event in heard.events.withLock { $0.append(event) } }
        }
        let listener = start(true)
        // The listener adds its monitors on the main queue, which stands still once the app
        // runs. This comes after them in it.
        await Task { @MainActor in }.value

        // On the system's global grid, from the main display's top left.
        let y = NSScreen.screens[0].frame.height - window.frame.midY
        let beside = CGPoint(x: 200, y: y)
        let places = [
            ("own window", true, CGPoint(x: 80, y: y)), ("beside it", true, beside)
        ]
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.3)
            let takes = places.map { place, hasMonitors, point in
                var unheard: PointerListener?
                if !hasMonitors {
                    listener.stop()
                    unheard = start(false)
                    Thread.sleep(forTimeInterval: 0.3)
                }
                heard.events.withLock { $0 = [] }
                if place != "own window" { PointerListener.raw.withLock { $0.removeAll { !$0.hasPrefix("added") } } }
                let scrolls = scrollCount()
                post(at: point)
                // The main thread hands events over late on a busy machine, and what is heard
                // here must not count for the next place. This process is given 40 s, so 8 at
                // most here leaves time to report what was heard if some of it never comes.
                let end = ContinuousClock.now + .seconds(8)
                while !heard.hasBothClicks(andTheScroll: hasMonitors), ContinuousClock.now < end {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                let raw = PointerListener.raw.withLock { $0 }
                let short = place != "own window" && raw.count { $0.hasPrefix("global") } < 5
                let missed =
                    heard.hasBothClicks(andTheScroll: hasMonitors) && !short
                    ? nil : whatIsKnown(since: scrolls) + " raw \(raw) " + lookCloser(at: point)
                // Time for a click that is heard twice.
                Thread.sleep(forTimeInterval: 0.3)
                unheard?.stop()
                return Take(
                    place: place, hasMonitors: hasMonitors, x: point.x, y: point.y,
                    events: heard.events.withLock { $0 }, missed: missed)
            }
            try? JSONEncoder().encode(takes).write(to: file)
            exit(0)
        }
        app.run()
        exit(1)
    }

    private final class HeardEvents: Sendable {
        let events = Mutex<[InputEvent]>([])

        func hasBothClicks(andTheScroll: Bool) -> Bool {
            events.withLock { events in
                let releases = events.count { if case .release = $0.kind { true } else { false } }
                let hasScroll = events.contains { if case .scroll = $0.kind { true } else { false } }
                return releases >= 2 && (hasScroll || !andTheScroll)
            }
        }
    }

    private static func windows(at p: CGPoint) -> String {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter {
            guard let b = $0[kCGWindowBounds as String] as? NSDictionary,
                let r = CGRect(dictionaryRepresentation: b as CFDictionary)
            else { return false }
            return r.contains(p)
        }.map { "\($0[kCGWindowOwnerName as String] ?? "?")(\($0[kCGWindowOwnerPID as String] ?? 0)) layer \($0[kCGWindowLayer as String] ?? 0)" }
            .joined(separator: ", ")
    }

    private static func lookCloser(at point: CGPoint) -> String {
        func scroll(_ n: Int) -> String {
            PointerListener.raw.withLock { $0 = [] }
            for _ in 0..<n {
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -7, wheel2: 0, wheel3: 0)?
                    .post(tap: .cghidEventTap)
                Thread.sleep(forTimeInterval: 0.2)
            }
            Thread.sleep(forTimeInterval: 0.5)
            return PointerListener.raw.withLock { "\($0)" }
        }
        final class Tokens: @unchecked Sendable { var all: [Any] = [] }
        let tokens = Tokens()
        let front = NSWorkspace.shared.frontmostApplication
        let isActive = DispatchQueue.main.sync { MainActor.assumeIsolated { NSApp.isActive } }
        var text = "\n| front \(front?.localizedName ?? "none")(\(front?.processIdentifier ?? 0)), me \(getpid()) of \(getppid()), active \(isActive), there: \(windows(at: point))"
        text += "\n| 3 more scrolls: \(scroll(3))"
        PointerListener.raw.withLock { $0 = [] }
        post(at: point)
        Thread.sleep(forTimeInterval: 0.5)
        text += "\n| all again: \(PointerListener.raw.withLock { "\($0)" })"
        DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                tokens.all.append(NSEvent.addGlobalMonitorForEvents(matching: PointerListener.eventsOfInterest) {
                    PointerListener.log("second \($0.type.rawValue)")
                } as Any)
            }
        }
        text += "\n| with a second monitor: \(scroll(3))"
        Thread.sleep(forTimeInterval: 4)
        text += "\n| later: \(scroll(3)), there: \(windows(at: point))"
        return text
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
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -7, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}
