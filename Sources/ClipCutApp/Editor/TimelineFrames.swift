import ClipCutCore

/// A frame's place on the film: where it is drawn, and the moment of the recording it shows.
struct FilmFramePlace: Equatable, Sendable {
    /// Its left edge, in the strip's points.
    let x: Double
    /// How much of its width shows. The last frame of a piece of film is cut off there.
    let width: Double
    /// The moment of the recording to show.
    let moment: MediaTime
    /// The earliest moment whose frame the reader may give for it: half a step of the
    /// grid before, and never from before its own piece of film. With a key frame in
    /// between there is less to decode.
    let earliest: MediaTime
    /// Until its own frame is read, one read for another moment in this range stands in:
    /// no further off than the length of film a place covers, and from its own piece. So
    /// the frames stay while the film slides, is scrolled or has an end dragged.
    let near: ClosedRange<MediaTime>
    /// Where the footage of its piece of film starts, with a cut before it. In the first piece
    /// that is before the left handle: what is only trimmed is not cut, and a frame from there
    /// stays while the handle is dragged, until its new read.
    var uncutFrom = MediaTime.zero
    /// How much of its left side is under a splice, while the film slides.
    var hidden = 0.0

    /// Whether a picture taken from the moment `from`, when none before `earliest` was
    /// allowed, can show here. One from before the footage of this piece can be of a cut, also
    /// when it was asked for by a moment that is still there. Only a frame that was read for
    /// this piece can be from before it: the one still on screen after the cut.
    func canShow(from: MediaTime, earliest: MediaTime) -> Bool { from >= uncutFrom || earliest >= uncutFrom }
}

/// What could not be read, and when it may be tried again: a read can fail for a passing
/// reason, such as a busy decoder. What failed rests until the next round, and is given up
/// after `most` tries.
struct FilmFrameTries<Key: Hashable> {
    static var most: Int { 3 }
    private var failures: [Key: Int] = [:]
    private var resting: Set<Key> = []

    mutating func failed(_ key: Key) {
        // More than any view holds, so what is in view is not forgotten and tried for ever.
        if failures.count >= 4096 { (failures, resting) = ([:], []) }
        failures[key, default: 0] += 1
        resting.insert(key)
    }

    /// Forgets the failures of `key`, so a later one is again its first.
    mutating func succeeded(_ key: Key) { failures[key] = nil }

    func canTry(_ key: Key) -> Bool { !resting.contains(key) }

    /// Whether `key` rests now, and will be tried again.
    func isWaiting(_ key: Key) -> Bool { resting.contains(key) && failures[key, default: 0] < Self.most }

    /// Starts the next round: what has tries left may be tried again.
    mutating func startRound() {
        resting = resting.filter { failures[$0, default: 0] >= Self.most }
    }
}

/// Lays frames from the recording along the film: one after another in every piece between
/// two splices, each showing a moment from the stretch of film it covers.
enum FilmFrameLayout {
    /// Frames keep this far from each end of a piece of film.
    static let inset = 6.0
    /// The room between two frames.
    static let gap = 2.0
    /// How tall a frame is on the film.
    static let height = 42.0
    /// The longest time between two key frames of a recording.
    static let keyFrames = MediaTime.milliseconds(2000)

    /// The frames that show between `left` and `right`, from left to right. `frameWidth`
    /// is from one frame's left edge to the next one's. Never more than `most`. `runs` is
    /// how the film's runs are counted while it slides. While the video plays, a frame may be
    /// from as far back as the last key frame: any later one is decoded from there, and on a
    /// zoomed film that comes to many times the work of playing.
    static func places(
        on film: TimelineFilm, runs: [TimelineFilm.Run]? = nil, scale: TimelineScale, frameWidth: Double,
        from left: Double, to right: Double, isPlaying: Bool = false, most: Int = 1000
    ) -> [FilmFramePlace] {
        guard frameWidth.isFinite, frameWidth > gap + 2 else { return [] }
        let step = step(forSeconds: frameWidth / scale.pointsPerSecond).nanoseconds
        let cover = scale.time(forPoints: frameWidth)
        let back = MediaTime(nanoseconds: isPlaying ? max(step / 2, keyFrames.nanoseconds) : step / 2)
        var places: [FilmFramePlace] = []
        for run in runs ?? film.runs {
            // Where it shows, and where its frames are counted from.
            let (start, to) = (scale.x(of: run.start) + inset, scale.x(of: run.end) - inset)
            let from = scale.x(of: run.origin) + inset
            guard to > start, to >= left, start <= right else { continue }
            // The first moment of this piece: after the footage a splice here took out.
            let first = film.sourceTime(at: run.start, side: .latest) - (run.start - run.origin)
            // While the film slides, the run can start with footage that is under the splice.
            let uncutFrom = min(film.uncutStart(at: run.start), first)
            let last = max(film.sourceTime(at: run.end, side: .earliest), first)
            let numbers = TimelineLayout.repeats(
                from: from, every: frameWidth, reach: 0...(frameWidth - gap), showingFrom: max(left, start),
                to: min(right, to))
            for number in numbers {
                let x = from + Double(number) * frameWidth
                let shown = max(x, start)
                let width = min(x + frameWidth - gap, to) - shown
                guard width > 0 else { continue }
                // Moments are kept to a grid, so the same frames serve while the film is
                // scrolled, a little zoomed, or has an end dragged. Each is the first on
                // the grid from its place's left edge on, and none is from outside its own
                // piece. Where the piece ends before the grid comes round, the place shows
                // the grid's moment before, or the piece's first. Places can share a moment:
                // the last two of a piece then do, and so do neighbours at a zoom so close
                // that each covers less than a step.
                let starts = first + scale.time(forPoints: x - from)
                let before = MediaTime(nanoseconds: starts.nanoseconds / step * step)
                let next = before == starts ? starts : before + MediaTime(nanoseconds: step)
                let onGrid = next < last ? next : max(before, first)
                let earliest = max(onGrid - back, first)
                // The piece's last moment is the first of the footage cut after it.
                let latest = max(min(onGrid + cover, last - MediaTime(nanoseconds: 1)), onGrid)
                let near = max(onGrid - cover, first)...latest
                places.append(
                    FilmFramePlace(
                        x: shown, width: width, moment: onGrid, earliest: earliest, near: near, uncutFrom: uncutFrom,
                        hidden: shown - x))
                if places.count >= most { return places }
            }
        }
        return places
    }

    /// The moment, of those `read`, whose frame stands in for a place whose own is not
    /// read: the nearest one in the place's range that `canShow` there. `read` is in order.
    static func standIn(
        for place: FilmFramePlace, among read: [MediaTime], where canShow: (MediaTime) -> Bool = { _ in true }
    ) -> MediaTime? {
        var (low, high) = (read.startIndex, read.endIndex)
        while low < high {
            let middle = low + (high - low) / 2
            if read[middle] < place.moment { low = middle + 1 } else { high = middle }
        }
        let after = read[low...].prefix { place.near.contains($0) }.first(where: canShow)
        let before = read[..<low].reversed().prefix { place.near.contains($0) }.first(where: canShow)
        guard let after, let before else { return after ?? before }
        return after - place.moment < place.moment - before ? after : before
    }

    /// The grid for frames whose places each cover `seconds` of film: an eighth of a
    /// second, doubled for as long as a place still covers it.
    static func step(forSeconds seconds: Double) -> MediaTime {
        var step: Int64 = 125_000_000
        var doublings = 0
        while seconds.isFinite, doublings < 20, Double(step * 2) <= seconds * 1e9 {
            step *= 2
            doublings += 1
        }
        return MediaTime(nanoseconds: step)
    }
}
