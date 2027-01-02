import Foundation
import CoreGraphics
import CoreMedia
import ScreenCaptureKit
import Synchronization

/// Keeps a recorded window at its own size and place in the picture while something attached
/// to it, such as a sheet, reaches past its edge.
///
/// ScreenCaptureKit films a window together with those attached to it, and scales them all
/// down to fit the picture. Each frame says how large the part it shows is. When that is not
/// the window's size, the stream is asked for the part with the window, and its frames are
/// held back until they show that. Where the window is in what is filmed follows from the
/// app's windows on screen: those that account for the size are the attached ones, since
/// nothing else tells them from the app's other windows.
///
/// Menus and pop-overs don't need this: macOS keeps them inside a window that is filmed.
final class WindowCut: Sendable {
    /// The recorded window, and its app's other windows, front to back.
    struct Seen: Equatable {
        var window: CGRect
        var others: [Other]

        /// The others that reach past the window's edge, placed from its top left.
        var reachingOut: [Other] {
            others.filter { !window.insetBy(dx: -WindowCut.slack, dy: -WindowCut.slack).contains($0.bounds) }
                .map { Other(id: $0.id, bounds: $0.bounds.offsetBy(dx: -window.minX, dy: -window.minY)) }
        }

        var known: Set<CGWindowID> { Set(others.map(\.id)) }
    }

    struct Other: Equatable {
        var id: CGWindowID
        var bounds: CGRect

        func isAbout(_ other: Other) -> Bool {
            id == other.id && WindowCut.isAbout(bounds.size, other.bounds.size)
                && abs(bounds.minX - other.bounds.minX) <= WindowCut.slack
                && abs(bounds.minY - other.bounds.minY) <= WindowCut.slack
        }
    }

    typealias See = @Sendable () -> Seen?
    /// Asks the stream for a part of what is filmed, or for all of it. `answered` is called after.
    typealias Change = @Sendable (_ part: CGRect?) -> Void

    /// What the stream is asked for.
    struct Cut {
        /// In points from the top left of all that is filmed, or `nil` for all of it.
        var part: CGRect?
        /// The size of all that is filmed then.
        var all: CGSize?
        /// The attached windows that reached out then, and every other window of the app.
        var attached: [Other] = []
        var known: Set<CGWindowID> = []

        /// Whether the part still holds the window. Once all that was attached is gone it can:
        /// the frames say so if not.
        func isCurrent(_ seen: Seen) -> Bool {
            guard let part, isAbout(part.size, seen.window.size) else { return false }
            let out = seen.reachingOut
            guard out.allSatisfy({ known.contains($0.id) }) else { return false }
            guard !hasLostAll(seen) else { return true }
            return attached.allSatisfy { one in out.contains { $0.isAbout(one) } }
        }

        /// Whether none of what was attached is on screen any more.
        func hasLostAll(_ seen: Seen) -> Bool {
            !seen.others.contains { other in attached.contains { $0.id == other.id } }
        }

        /// The part for the same attached windows after they or the window have moved or changed
        /// size, or `nil` if that isn't all that has happened.
        func following(_ seen: Seen) -> Cut? {
            let out = seen.reachingOut
            let now = out.filter { other in attached.contains { $0.id == other.id } }
            guard part != nil, !attached.isEmpty, now.count == attached.count,
                out.allSatisfy({ known.contains($0.id) })
            else { return nil }
            return Cut(seen, attached: now)
        }

        /// All of it.
        init() {}

        /// The window alone, out of itself and `attached`.
        init(_ seen: Seen, attached: [Other]) {
            let window = CGRect(origin: .zero, size: seen.window.size)
            let all = attached.reduce(window) { $0.union($1.bounds) }
            part = window.offsetBy(dx: -all.minX, dy: -all.minY)
            self.all = all.size
            self.attached = attached
            known = seen.known
        }
    }

    private struct State {
        var hasEnded = false
        var see: See?
        var change: Change?
        /// What the stream was last asked for, and what it filmed before that.
        var cut = Cut()
        var before = Cut()
        /// The newest that was for a part.
        var newest: Cut?
        /// Whether the stream has still to answer.
        var isChanging = false
        /// Whether it was asked because the window is being resized. Its frames are only a
        /// little behind then, as they are without a cut.
        var isResizing = false
        /// Frames from before this show what was asked for earlier.
        var changedAt: Int64 = .min
        /// What a frame showed that was held back because the stream had only just answered, or
        /// taken without a look. It can be the last one a still window sends. Also what all that
        /// is filmed showed when a part of it was refused.
        var unsettled: CGSize?
        /// The size the last good frame showed, and one that nothing accounts for.
        var good: CGSize?
        var unexplained: CGSize?
        var lookedAt: Int64 = .min
        /// The last look after a change of size that found nothing attached.
        var resizedAt: Int64 = .min
        /// The window's size when it was last seen on screen.
        var window: CGSize?
        var odd = 0
        /// When frames began to be held back, and when the last one was.
        var held: (since: Int64, last: Int64)?
        /// Until then every frame is taken as it is.
        var takesAllUntil: Int64 = .min
        /// Until then the stream isn't asked for anything either.
        var refusedUntil: Int64 = .min
        /// Changes in a row that were refused or didn't help. Each makes the next wait longer.
        var failures = 0
        /// Whether the stream can still film a part that it seemed to refuse, if it was only late.
        var canBeLate = false
        var longestHold = WindowCut.longestHold

        mutating func ask(for cut: Cut, at now: Int64, isResizing: Bool = false) -> () -> Void {
            WindowCut.log("ASK \(WindowCut.ms(now)) \(cut.part.map { "\($0)" } ?? "all")")
            (before, self.cut) = (self.cut, cut)
            if cut.part != nil { newest = cut }
            // Given up once is enough until the stream has answered.
            if now < takesAllUntil { takesAllUntil = .max }
            self.isResizing = isResizing
            isChanging = true
            (good, unexplained, unsettled) = (nil, nil, nil)
            return { [change] in change?(cut.part) }
        }

        mutating func take(_ filmed: CGSize) -> Bool {
            good = filmed
            unexplained = nil
            held = nil
            return true
        }

        /// Whether to take a frame that isn't right: no, unless that has gone on for too long.
        mutating func takesAnyway(at now: Int64) -> Bool {
            guard now >= takesAllUntil else { return true }
            let since = held.flatMap { now - $0.last > longestHold ? nil : $0.since } ?? now
            held = (since, now)
            guard now - since > longestHold else { return false }
            held = nil
            takesAllUntil = isChanging ? .max : now + pauseAfterGivingUp
            return true
        }

        mutating func fail(at now: Int64) {
            held = nil
            refusedUntil = now + pauseAfterGivingUp << min(failures, 6)
            failures += 1
        }
    }

    private let state: Mutex<State>

    static let trace = Mutex<[String]>([])
    static func log(_ line: String) {
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        trace.withLock { $0.append(String(format: "%.4f ", now) + line) }
    }
    static func ms(_ nanoseconds: Int64) -> String {
        nanoseconds == .min ? "min" : nanoseconds == .max ? "max" : String(format: "%.4f", Double(nanoseconds) / 1e9)
    }
    private static func text(_ state: State) -> String {
        "cut=\(state.cut.part.map { "\($0)" } ?? "all") before=\(state.before.part.map { "\($0)" } ?? "all") "
            + "changing=\(state.isChanging) resizing=\(state.isResizing) changedAt=\(ms(state.changedAt)) looked=\(ms(state.lookedAt)) "
            + "good=\(state.good.map { "\($0)" } ?? "-") unexplained=\(state.unexplained.map { "\($0)" } ?? "-") "
            + "unsettled=\(state.unsettled.map { "\($0)" } ?? "-") takesAll=\(ms(state.takesAllUntil)) refused=\(ms(state.refusedUntil)) failures=\(state.failures)"
    }

    init(longestHold: Int64 = WindowCut.longestHold) { state = Mutex(State(longestHold: longestHold)) }

    /// Sizes and places this close are the same, in points.
    static let slack: CGFloat = 1
    /// Frames from before a change can arrive after the stream's answer.
    static let settling: Int64 = 50_000_000
    /// The longest the recording shows the picture from before.
    static let longestHold: Int64 = 500_000_000
    static let pauseAfterGivingUp: Int64 = 1_000_000_000
    /// How often to look at the app's windows while only a part is filmed.
    static let lookEvery: Int64 = 50_000_000

    /// Does nothing until this is called, and after `end`.
    func start(see: @escaping See, change: @escaping Change) {
        let logged: See = {
            let seen = see()
            WindowCut.log("  SEEN \(seen.map { "\($0.window) others \($0.others.map { "\($0.id):\($0.bounds)" })" } ?? "nothing")")
            return seen
        }
        state.withLock { if !$0.hasEnded { ($0.see, $0.change) = (logged, change) } }
    }

    func end() {
        state.withLock { state in
            let odd = state.odd
            state = State()
            (state.hasEnded, state.odd) = (true, odd)
        }
    }

    /// How many frames were taken although they didn't show just the window: too few or too many
    /// points, as while it is resized, or with what sticks out when that couldn't be cut off.
    var oddFrames: Int { state.withLock { $0.odd } }

    /// Whether to record a frame that shows `filmed` points, timed at `now` in nanoseconds.
    func takes(_ filmed: CGSize, at now: Int64) -> Bool {
        let (takes, change) = state.withLock { state -> (Bool, (() -> Void)?) in
            let old = Self.text(state)
            let answer = Self.takes(filmed, at: now, &state)
            Self.log("FRAME \(Self.ms(now)) filmed=\(filmed) takes=\(answer.0) asks=\(answer.1 != nil) | \(old) | then \(Self.text(state))")
            if answer.0, let window = state.window, !Self.isAbout(filmed, window) { state.odd += 1 }
            return answer
        }
        change?()
        return takes
    }

    private static func takes(_ filmed: CGSize, at now: Int64, _ state: inout State) -> (Bool, (() -> Void)?) {
        guard let see = state.see else { return (true, nil) }
        let isSettled = !state.isChanging && now >= state.changedAt
        guard now >= state.refusedUntil else {
            // Kept for when the wait is over.
            state.unsettled = state.cut.part == nil ? filmed : nil
            return (isSettled || state.takesAnyway(at: now), nil)
        }
        state.unsettled = isSettled ? nil : filmed
        let hasJustLooked = now < state.lookedAt.addingReportingOverflow(lookEvery).partialValue
        // Nothing is read while all is filmed and its size stays the same.
        if isSettled, let good = state.good, isAbout(good, filmed), state.cut.part == nil || hasJustLooked {
            return (true, nil)
        }
        if isSettled, hasJustLooked, let size = state.unexplained, isAbout(size, filmed) {
            return (true, nil)
        }
        // While a window is resized every frame has another size.
        if state.cut.part == nil {
            guard isSettled else { return (state.takesAnyway(at: now), nil) }
            if now < state.resizedAt.addingReportingOverflow(lookEvery).partialValue {
                state.unsettled = filmed
                return (true, nil)
            }
        } else if !isSettled, state.isResizing {
            return (true, nil)
        } else if !isSettled, hasJustLooked, let part = state.cut.part {
            let isPart = state.before.part == nil && isAbout(filmed, part.size)
            return (isPart ? state.take(filmed) : state.takesAnyway(at: now), nil)
        }
        let seen = see()
        state.lookedAt = now
        if let seen { state.window = seen.window.size }
        guard state.cut.part == nil else { return part(filmed, at: now, isSettled: isSettled, seen, &state) }
        let isFirst = state.good == nil && state.unexplained == nil
        let answer = whole(filmed, at: now, seen, &state)
        if !isFirst, answer.1 == nil { state.resizedAt = now }
        return answer
    }

    /// Whether to take a frame that shows all that is filmed, and what to ask for.
    private static func whole(
        _ filmed: CGSize, at now: Int64, _ seen: Seen?, _ state: inout State
    ) -> (Bool, (() -> Void)?) {
        if let seen {
            if isAbout(filmed, seen.window.size) { return (state.take(filmed), nil) }
            if let cut = part(of: filmed, seen) {
                return (state.takesAnyway(at: now), state.ask(for: cut, at: now))
            }
            // After a sheet, all that is filmed can stay as large as it was.
            if var newest = state.newest, let part = newest.part, let all = newest.all,
                isAbout(all, filmed), isAbout(part.size, seen.window.size)
            {
                (newest.attached, newest.known) = ([], seen.known)
                return (state.takesAnyway(at: now), state.ask(for: newest, at: now))
            }
            if state.canBeLate, filmed.width < seen.window.width - slack || filmed.height < seen.window.height - slack {
                state.canBeLate = false
                return (state.takesAnyway(at: now), state.ask(for: Cut(), at: now))
            }
        }
        // Something else, such as a window that is being resized or one that isn't on screen.
        state.unexplained = filmed
        state.held = nil
        return (true, nil)
    }

    /// Whether to take a frame that shows a part of what is filmed, and what to ask for.
    private static func part(
        _ filmed: CGSize, at now: Int64, isSettled: Bool, _ seen: Seen?, _ state: inout State
    ) -> (Bool, (() -> Void)?) {
        // A window on another Space still has the size it had.
        let size = seen?.window.size ?? state.cut.part?.size ?? .zero
        let isCurrent = seen.map(state.cut.isCurrent) ?? true
        // Until the change has settled, a frame of the part before is the same size.
        if isCurrent, isAbout(filmed, size), isSettled || state.before.part == nil {
            if isSettled { state.failures = 0 }
            return (state.take(filmed), nil)
        }
        guard isSettled else { return (state.takesAnyway(at: now), nil) }
        if !isCurrent, let seen, let next = state.cut.following(seen) {
            let isResizing = !isAbout(size, state.cut.part?.size ?? .zero)
            return (isResizing || state.takesAnyway(at: now), state.ask(for: next, at: now, isResizing: isResizing))
        }
        // All of it again, to see how large that is now. A part that never showed just the window,
        // with all that was attached still there, was the wrong one. Asking for it again at once
        // would go on for good.
        if isCurrent, let seen, state.good == nil, !state.isResizing,
            state.cut.attached.isEmpty || !state.cut.hasLostAll(seen)
        {
            state.fail(at: now)
        }
        return (state.takesAnyway(at: now), state.ask(for: Cut(), at: now))
    }

    /// The stream says at `now` that nothing has changed. While a part is filmed it can say so
    /// after an attached window has gone, and a still window then sends no frame without it.
    func idled(at now: Int64) { look(at: now)?() }

    /// Whether to record a picture that was asked for and has come at `now`. It doesn't say how
    /// much it shows, as the stream's own do, so the app's windows are always looked at afresh.
    /// Not while something else is being asked for or that has only just been answered, nor after
    /// all was until a frame has shown how much that is.
    func takesPicture(at now: Int64) -> Bool {
        let old = state.withLock { Self.text($0) }
        let answer = takesPictureReally(at: now)
        Self.log("PICTURE \(Self.ms(now)) takes=\(answer) | \(old)")
        return answer
    }

    private func takesPictureReally(at now: Int64) -> Bool {
        if let change = look(at: now, isAfresh: true) {
            change()
            return false
        }
        return state.withLock { state in
            guard state.newest != nil, now >= state.refusedUntil else { return true }
            let isKnown = state.cut.part != nil || state.good != nil || state.unexplained != nil
            return !state.isChanging && now >= state.changedAt && isKnown
        }
    }

    private func look(at now: Int64, isAfresh: Bool = false) -> (() -> Void)? {
        state.withLock { state in
            guard let see = state.see, state.cut.part != nil || state.unsettled != nil,
                !state.isChanging, now >= state.changedAt,
                now >= state.refusedUntil,
                isAfresh || now >= state.lookedAt.addingReportingOverflow(Self.lookEvery).partialValue
            else { return nil }
            let seen = see()
            state.lookedAt = now
            if state.cut.part == nil, let filmed = state.unsettled {
                state.unsettled = nil
                return Self.whole(filmed, at: now, seen, &state).1
            }
            guard let seen else { return nil }
            if !state.cut.isCurrent(seen) { return state.ask(for: state.cut.following(seen) ?? Cut(), at: now) }
            return !state.cut.attached.isEmpty && state.cut.hasLostAll(seen) ? state.ask(for: Cut(), at: now) : nil
        }
    }

    /// The stream has answered at `now`. If it has refused, or hasn't answered in time, it films
    /// what it did before, and is not asked again for a while. Returns what it films.
    func answered(at now: Int64, refused: Bool) -> CGRect? {
        state.withLock { state in
            Self.log("ANSWER \(Self.ms(now)) refused=\(refused)")
            state.isChanging = false
            state.changedAt = refused ? now : now + Self.settling
            if state.takesAllUntil == .max { state.takesAllUntil = state.changedAt }
            if refused {
                if state.before.part == nil { state.unsettled = state.cut.all }
                state.canBeLate = state.cut.part != nil
                state.cut = state.before
                state.fail(at: now)
            }
            return state.cut.part
        }
    }

    /// The part of what is filmed that holds the window, if some of the app's windows account
    /// for the size of it all: one, two, or all of those that reach out. `nil` if it could be
    /// in more than one place.
    static func part(of filmed: CGSize, _ seen: Seen) -> Cut? {
        let out = seen.reachingOut
        let pairs = out.indices.flatMap { first in out[(first + 1)...].map { [out[first], $0] } }
        var found: Cut?
        for attached in out.map({ [$0] }) + pairs + [out] where !attached.isEmpty {
            // The size first, since an app can have many windows.
            let all = attached.reduce(CGRect(origin: .zero, size: seen.window.size)) { $0.union($1.bounds) }
            guard isAbout(all.size, filmed) else { continue }
            let cut = Cut(seen, attached: attached)
            guard let part = cut.part else { continue }
            if let other = found?.part {
                guard abs(other.minX - part.minX) <= slack, abs(other.minY - part.minY) <= slack else { return nil }
            } else {
                found = cut
            }
        }
        return found
    }

    static func isAbout(_ size: CGSize, _ other: CGSize) -> Bool {
        abs(size.width - other.width) <= slack && abs(size.height - other.height) <= slack
    }

    /// The size in points of the part a frame shows, before it is scaled to the picture.
    static func filmedSize(of buffer: CMSampleBuffer) -> CGSize? {
        let all = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
        guard let info = (all as? [[SCStreamFrameInfo: Any]])?.first,
            let content = (info[.contentRect] as? NSDictionary).flatMap({
                CGRect(dictionaryRepresentation: $0 as CFDictionary)
            }),
            let scale = info[.contentScale] as? CGFloat, scale > 0
        else { return nil }
        return CGSize(width: content.width / scale, height: content.height / scale)
    }

    /// The recorded window and the others of its app on screen now. Reads only their bounds
    /// and the process that owns them.
    static func look(at window: DisplayCaptureSource.Window) -> Seen? {
        let all = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        var seen: CGRect?
        var others: [Other] = []
        for info in all where info[kCGWindowOwnerPID as String] as? pid_t == window.processID {
            guard let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
            else { continue }
            guard let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            if id == window.id { seen = bounds } else { others.append(Other(id: id, bounds: bounds)) }
        }
        return seen.map { Seen(window: $0, others: others) }
    }
}
