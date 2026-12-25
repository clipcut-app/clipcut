import Testing

@testable import ClipCutApp

/// The room at the header's far end as a save starts, is asked about and ends.
struct HeaderRoomTests {
    private static let button = HeaderRoom.Layout(part: .button)
    private static let row = HeaderRoom.Layout(part: .row, hasStop: true)
    private static let rowWithoutStop = HeaderRoom.Layout(part: .row)
    private static let question = HeaderRoom.Layout(part: .question(.stopSaving))

    /// A window that has just opened.
    private func opened() -> HeaderRoom {
        var room = HeaderRoom()
        #expect(!room.measured(150, for: Self.button, shown: .button))
        return room
    }

    @Test func theRowSlidesInAndSaveMP4GetsItsRoomAtOnce() {
        var room = opened()
        #expect(!room.show(Self.row))
        #expect(room.width == 150)
        #expect(room.measured(285, for: Self.row, shown: .row))
        #expect(room.width == 285)
        #expect(!room.show(Self.button))
        #expect(room.width == 150)
    }

    /// The first save ended with a row that had lost its Stop. The next one starts with it.
    @Test func theNextSaveSlidesToTheRowWithStop() {
        var room = opened()
        _ = room.show(Self.row)
        _ = room.measured(285, for: Self.row, shown: .row)
        #expect(!room.measured(216, for: Self.rowWithoutStop, shown: .row))
        #expect(room.width == 216)
        _ = room.show(Self.button)

        #expect(room.show(Self.row))
        #expect(room.width == 285)
        #expect(!room.measured(285, for: Self.row, shown: .row))
        #expect(room.width == 285)
    }

    /// The file starts to move into place while the question is up.
    @Test func theRowThatComesBackWithoutStopSlidesToItsOwnWidth() {
        var room = opened()
        _ = room.show(Self.row)
        _ = room.measured(285, for: Self.row, shown: .row)
        _ = room.show(Self.question)
        #expect(room.measured(403, for: Self.question, shown: .question(.stopSaving)))

        #expect(!room.show(Self.rowWithoutStop))
        #expect(room.width == 403)
        #expect(room.measured(216, for: Self.rowWithoutStop, shown: .row))
        #expect(room.width == 216)
    }

    /// The row was laid out late, when the save had failed already.
    @Test func aPartOnItsWayOutTakesNoRoom() {
        var room = opened()
        _ = room.show(Self.row)
        _ = room.show(Self.button)
        #expect(!room.measured(285, for: Self.row, shown: .button))
        #expect(room.width == 150)
    }
}
