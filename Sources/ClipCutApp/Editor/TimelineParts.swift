import ClipCutCore

/// A part of the film that the keyboard and VoiceOver go to: a splice, a split, or a piece
/// between two lines.
struct FilmPart: Sendable, Identifiable {
    /// A piece goes by the line it starts at, so it is still the same one once a later part
    /// of it is cut off.
    let id: String
    let selection: TimelineModel.Selection
    /// Where it is on the film. A line starts and ends in one place.
    let span: TimelineMark
    /// Which piece it is, from 1, and how many there are. Nil for a line.
    var number: (Int, of: Int)?

    var isPiece: Bool { number != nil }

    /// The middle of it, which tells a piece from the line it starts at.
    var middle: MediaTime { span.start + MediaTime(nanoseconds: span.length.nanoseconds / 2) }
}

extension TimelineModel {
    /// The film's parts in the order they play. A film in one piece has no piece to go to. Kept
    /// until the timeline changes: there can be thousands.
    var filmParts: [FilmPart] {
        let change = editor.timelineChanges
        if let partsCache, partsCache.change == change { return partsCache.parts }
        let parts = findFilmParts()
        partsCache = (change, parts)
        return parts
    }

    private func findFilmParts() -> [FilmPart] {
        let film = film
        let lines =
            (film.splices.map { (id: "splice \($0.id)", part: Selection.splice($0.id), place: $0.position) }
            + film.splits.map { (id: "split \($0.id)", part: Selection.split($0.id), place: $0.position) })
            .sorted { $0.place < $1.place }
        let pieces = lines.count { $0.place > film.start && $0.place < film.end } + 1
        var parts: [FilmPart] = []
        var piece = (start: film.start, id: "piece", number: 1)
        func endPiece(at end: MediaTime) {
            guard pieces > 1, end > piece.start else { return }
            let span = TimelineMark(start: piece.start, end: end)
            parts.append(
                FilmPart(id: piece.id, selection: .piece(span), span: span, number: (piece.number, of: pieces)))
            piece.number += 1
        }
        for line in lines {
            endPiece(at: line.place)
            parts.append(
                FilmPart(id: line.id, selection: line.part, span: TimelineMark(start: line.place, end: line.place)))
            (piece.start, piece.id) = (line.place, "piece after \(line.id)")
        }
        endPiece(at: film.end)
        return parts
    }

    /// The id of the part that is selected.
    var selectedFilmPart: String? {
        switch selection {
        case .splice, .split, .piece: filmParts.first { $0.selection == selection }?.id
        case .mark, .zoom, nil: nil
        }
    }

    /// Space on a part that has the keyboard, or a press by VoiceOver, selects it. On the
    /// one that is selected it lets go.
    func select(part: FilmPart) {
        switch part.selection {
        case .splice(let id): selectSplice(id)
        case .split(let id): selectSplit(id)
        case .piece(let piece): selectPiece(piece)
        case .mark, .zoom: break
        }
    }

    /// ⌫ on a part that has the keyboard does to it what it does once the part is selected.
    /// A piece that has to stay is selected, and the status line says why.
    func delete(part: FilmPart) {
        if selection != part.selection { select(part: part) }
        if selection == part.selection { delete() }
    }

    /// VoiceOver's name for a part, which is a button.
    func spoken(_ part: FilmPart) -> String {
        let film = film
        switch part.selection {
        case .splice(let id):
            return film.splices.first { $0.id == id }.map(spokenSplice) ?? ""
        case .split:
            let place = PreviewPlayback.spoken(film.outputTime(at: part.span.start))
            return "Cut at \(place), nothing removed. Press Delete to join."
        case .piece(let piece):
            let (number, count) = part.number ?? (1, of: 1)
            let span = TimelineSpeech.span(
                from: film.outputTime(at: piece.start), to: film.outputTime(at: piece.end))
            return "Piece \(number) of \(count), \(span). Press Delete to remove it."
        case .mark, .zoom:
            return ""
        }
    }
}
