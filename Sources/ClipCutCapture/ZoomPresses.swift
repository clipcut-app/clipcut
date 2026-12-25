import ClipCutCore

/// The presses `ZoomPlanner` needs from a recording, kept few however many come.
///
/// The planner joins presses less than `ZoomPlanner.joinGap` apart into one zoom that
/// runs from the first to the last. A press with a kept press less than `joinGap` before
/// it, and a newer press less than `joinGap` after that one, is neither the first nor the
/// last of its zoom, and the presses on either side still join without it, so it is
/// dropped. Then no three kept presses in a row are less than `joinGap` from first to
/// last, and once the planner's limit of zooms is reached no more are kept.
///
/// The planner leaves out a press at or after the recording's end, which is only known
/// at the stop, so a press is settled, and can push out the one before it, only once a
/// frame at or after it has been written. Presses outside the recorded picture are left
/// out as they settle, as the planner would.
struct ZoomPresses: Sendable {
    /// Settled presses: the only ones dropped to keep the list short.
    private var settled: [InputEvent] = []
    /// Presses after the newest frame written, in time order.
    private var pending: [InputEvent] = []
    /// Zooms that a newer press has closed.
    private var closed = 0

    /// The presses to plan from, in time order.
    var presses: [InputEvent] { settled + pending }

    /// Keeps `event` if it is a press. Events must come in time order.
    mutating func add(_ event: InputEvent) {
        guard case .press = event.kind, closed < ProjectLimits.maxZoomRegions else { return }
        pending.append(event)
    }

    /// Settles the presses up to `time`, the time of a frame just written to a movie
    /// `width` by `height` pixels.
    mutating func settle(through time: MediaTime, width: Int, height: Int) {
        guard let first = pending.first, first.time <= time else { return }
        let count = pending.firstIndex { $0.time > time } ?? pending.endIndex
        let ready = pending[..<count]
        pending.removeFirst(count)
        for press in ready where isInside(press, width: width, height: height) {
            settle(press)
        }
    }

    private mutating func settle(_ press: InputEvent) {
        guard closed < ProjectLimits.maxZoomRegions else { return }
        if settled.count >= 2, press.time - settled[settled.count - 2].time < ZoomPlanner.joinGap {
            settled.removeLast()
        } else if let last = settled.last, press.time - last.time >= ZoomPlanner.joinGap {
            closed += 1
            // The planner stops at its limit, so a press that would start another zoom is not needed.
            if closed == ProjectLimits.maxZoomRegions {
                pending.removeAll()
                return
            }
        }
        settled.append(press)
    }

    private func isInside(_ press: InputEvent, width: Int, height: Int) -> Bool {
        guard press.isValid, case .press(_, let x, let y) = press.kind else { return false }
        return x >= 0 && x < Double(width) && y >= 0 && y < Double(height)
    }
}
