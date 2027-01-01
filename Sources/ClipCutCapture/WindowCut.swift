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

    private struct State {
        var see: See?
        var change: Change?
        /// What the stream was last asked for, in points from the top left of all that is filmed.
        var part: CGRect?
        /// What it filmed before that.
        var before: CGRect?
        /// The attached windows that reached out then, and every other window of the app.
        var attached: [Other] = []
        var known: Set<CGWindowID> = []
        /// The newest part that was asked for and the size of all that was filmed then.
        var newest: (part: CGRect, filmed: CGSize)?
        /// Whether the stream has still to answer.
        var isChanging = false
        /// Frames from before this show what was asked for earlier.
        var changedAt: Int64 = .min
        /// The size the last good frame showed, and one that nothing accounts for.
        var good: CGSize?
        var unexplained: CGSize?
        var lookedAt: Int64 = .min
        var heldSince: Int64?
        /// Until then every frame is taken as it is.
        var givenUpUntil: Int64 = .min

        /// Whether the part that is filmed still holds the window. Once all that was attached is
        /// gone it can: the frames say so if not.
        func isCurrent(_ seen: Seen) -> Bool {
            guard let part, isAbout(part.size, seen.window.size) else { return false }
            let out = seen.reachingOut
            guard out.allSatisfy({ known.contains($0.id) }) else { return false }
            let ids = Set(attached.map(\.id))
            guard seen.others.contains(where: { ids.contains($0.id) }) else { return true }
            return attached.allSatisfy { one in out.contains { $0.isAbout(one) } }
        }

        /// Whether the picture can still show an attached window that has gone or moved.
        func isOutOfDate(_ seen: Seen) -> Bool {
            guard isCurrent(seen) else { return true }
            let ids = Set(attached.map(\.id))
            return !ids.isEmpty && !seen.others.contains { ids.contains($0.id) }
        }

        mutating func ask(for part: CGRect?, attached: [Other], _ seen: Seen) -> () -> Void {
            (before, self.part) = (self.part, part)
            self.attached = attached
            known = Set(seen.others.map(\.id))
            isChanging = true
            (good, unexplained) = (nil, nil)
            return { [change] in change?(part) }
        }

        mutating func take(_ filmed: CGSize) -> Bool {
            good = filmed
            unexplained = nil
            heldSince = nil
            return true
        }

        /// Holds a frame back, unless that has gone on for too long.
        mutating func hold(at now: Int64) -> Bool {
            let since = heldSince ?? now
            heldSince = since
            guard now - since > longestHold else { return false }
            heldSince = nil
            givenUpUntil = now + pauseAfterGivingUp
            return true
        }
    }

    private let state = Mutex(State())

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
        state.withLock { ($0.see, $0.change) = (see, change) }
    }

    func end() {
        state.withLock { ($0.see, $0.change) = (nil, nil) }
    }

    /// Whether to record a frame that shows `filmed` points, timed at `now` in nanoseconds.
    func takes(_ filmed: CGSize, at now: Int64) -> Bool {
        let (takes, change) = state.withLock { state -> (Bool, (() -> Void)?) in
            guard let see = state.see, now >= state.givenUpUntil else { return (true, nil) }
            let isSettled = !state.isChanging && now >= state.changedAt
            let hasJustLooked = now < state.lookedAt.addingReportingOverflow(Self.lookEvery).partialValue
            // Nothing is read while all is filmed and its size stays the same.
            if isSettled, let good = state.good, Self.isAbout(good, filmed), state.part == nil || hasJustLooked {
                return (true, nil)
            }
            if isSettled, hasJustLooked, let size = state.unexplained, Self.isAbout(size, filmed) {
                return (true, nil)
            }
            // Gone from the screen or closed.
            guard let seen = see() else { return (true, nil) }
            state.lookedAt = now
            let isWindow = Self.isAbout(filmed, seen.window.size)
            if isWindow, state.part == nil ? isSettled : state.isCurrent(seen) { return (state.take(filmed), nil) }
            guard isSettled else { return (state.hold(at: now), nil) }
            guard state.part == nil else {
                // All of it again, to see how large that is now.
                return (state.hold(at: now), state.ask(for: nil, attached: [], seen))
            }
            if let (part, attached) = Self.part(of: filmed, seen) {
                state.newest = (part, filmed)
                return (state.hold(at: now), state.ask(for: part, attached: attached, seen))
            }
            // After a sheet, all that is filmed can stay as large as it was.
            if let newest = state.newest, Self.isAbout(newest.filmed, filmed),
                Self.isAbout(newest.part.size, seen.window.size)
            {
                return (state.hold(at: now), state.ask(for: newest.part, attached: [], seen))
            }
            // Something else, such as a window that is being resized.
            state.unexplained = filmed
            state.heldSince = nil
            return (true, nil)
        }
        change?()
        return takes
    }

    /// The stream says at `now` that nothing has changed. While a part is filmed it can say so
    /// after an attached window has gone, and a still window then sends no frame without it.
    func idled(at now: Int64) {
        let change = state.withLock { state -> (() -> Void)? in
            guard let see = state.see, state.part != nil, !state.isChanging, now >= state.changedAt,
                now >= state.givenUpUntil,
                now >= state.lookedAt.addingReportingOverflow(Self.lookEvery).partialValue,
                let seen = see()
            else { return nil }
            state.lookedAt = now
            return state.isOutOfDate(seen) ? state.ask(for: nil, attached: [], seen) : nil
        }
        change?()
    }

    /// The stream has answered at `now`. If it has refused it films what it did before, and is
    /// not asked again for a while. Returns what it films.
    func answered(at now: Int64, refused: Bool) -> CGRect? {
        state.withLock { state in
            state.isChanging = false
            state.changedAt = now + Self.settling
            if refused {
                state.part = state.before
                state.heldSince = nil
                state.givenUpUntil = now + Self.pauseAfterGivingUp
            }
            return state.part
        }
    }

    /// The part of what is filmed that holds the window, if some of the app's windows account
    /// for the size of it all: one, two, or all of those that reach out.
    static func part(of filmed: CGSize, _ seen: Seen) -> (part: CGRect, attached: [Other])? {
        let out = seen.reachingOut
        let window = CGRect(origin: .zero, size: seen.window.size)
        let pairs = out.indices.flatMap { first in out[(first + 1)...].map { [out[first], $0] } }
        for attached in out.map({ [$0] }) + pairs + [out] where !attached.isEmpty {
            let all = attached.reduce(window) { $0.union($1.bounds) }
            if isAbout(all.size, filmed) { return (window.offsetBy(dx: -all.minX, dy: -all.minY), attached) }
        }
        return nil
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
