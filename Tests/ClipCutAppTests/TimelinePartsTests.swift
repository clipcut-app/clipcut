import ClipCutCore
import Testing

@testable import ClipCutApp

/// The film's parts for the keyboard and VoiceOver.
extension TimelineModelTests {
    @Test func thePartsOfTheFilmAreInTheOrderTheyPlay() throws {
        #expect(try makeTimeline().filmParts.isEmpty)
        let timeline = try makeSplitTimeline(30, 14.9)
        try timeline.editor.apply(.cut(range(20, 24)))
        #expect(
            timeline.filmParts.map(timeline.spoken) == [
                "Piece 1 of 4, 0 to 14.9 seconds. Press Delete to remove it.",
                "Cut at 14.9 seconds, nothing removed. Press Delete to join.",
                "Piece 2 of 4, 14.9 to 20 seconds. Press Delete to remove it.",
                "Splice at 20 seconds, 4 seconds removed. Press Delete to put it back.",
                "Piece 3 of 4, 20 to 26 seconds. Press Delete to remove it.",
                "Cut at 26 seconds, nothing removed. Press Delete to join.",
                "Piece 4 of 4, 26 to 38 seconds. Press Delete to remove it.",
            ])
        #expect(Set(timeline.filmParts.map(\.id)).count == 7)
    }

    @Test func aSpliceOnAHandleLeavesTheFilmInOnePiece() throws {
        let timeline = try makeTimeline()
        try timeline.editor.apply(.trim(range(2, 42)))
        try timeline.editor.apply(.cut(range(2, 4)))
        #expect(timeline.filmParts.map(\.id) == ["splice cut-1"])
        // A split further on makes two, and the splice comes before the first.
        try timeline.editor.apply(.split(at: seconds(10)))
        #expect(
            timeline.filmParts.map(\.id) == [
                "splice cut-1", "piece after splice cut-1", "split split-1", "piece after split split-1",
            ])
    }

    @Test func aPieceIsStillTheSameOneOnceItsEndIsCutOff() throws {
        let timeline = try makeSplitTimeline(10)
        let last = try #require(timeline.filmParts.last)
        try timeline.editor.apply(.split(at: seconds(20)))
        let now = try #require(timeline.filmParts.first { $0.id == last.id })
        #expect(now.span == TimelineMark(start: seconds(10), end: seconds(20)))
    }

    @Test func spaceOnAPartSelectsItAndASecondLetsGo() throws {
        let timeline = try makeSplitTimeline(10, 20)
        let parts = timeline.filmParts
        timeline.select(part: parts[2])
        #expect(timeline.selectedPiece == TimelineMark(start: seconds(10), end: seconds(20)))
        #expect(timeline.selectedFilmPart == parts[2].id)
        #expect(try playhead(timeline) == seconds(10))
        timeline.select(part: parts[2])
        #expect(timeline.selection == nil)
        #expect(timeline.selectedFilmPart == nil)
        // A playhead that is in the piece stays where it is.
        timeline.movePlayhead(to: seconds(15))
        timeline.select(part: parts[2])
        #expect(try playhead(timeline) == seconds(15))
        timeline.select(part: parts[1])
        #expect(timeline.selectedSplit?.position == seconds(10))
        #expect(timeline.selectedFilmPart == parts[1].id)
    }

    @Test func deleteOnAPartTakesItAwayChosenOrNot() throws {
        let timeline = try makeSplitTimeline(10, 20)
        timeline.delete(part: timeline.filmParts[2])
        #expect(cuts(timeline) == [range(10, 20)])
        timeline.editor.undo()
        timeline.delete(part: timeline.filmParts[1])
        #expect(splits(timeline) == [seconds(20)])
        // A piece that has to stay is selected, and the status line says why.
        try timeline.editor.apply(.trim(range(0, 20.4)))
        timeline.delete(part: timeline.filmParts[0])
        #expect(timeline.selectedPiece == TimelineMark(start: .zero, end: seconds(20)))
        #expect(timeline.status == .tooLittleLeft)
        #expect(cuts(timeline).isEmpty)
    }
}
