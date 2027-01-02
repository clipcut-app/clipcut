import CoreGraphics
import Synchronization
import Testing

@testable import ClipCutCapture

/// A stream that films a window of 300 by 240 points, and windows that come and go around it.
@Suite struct WindowCutTests {
    static let window = CGRect(x: 250, y: 278, width: 300, height: 240)
    /// 250 points out on each side, and 92 below.
    static let sheet = WindowCut.Other(id: 2, bounds: CGRect(x: 0, y: 310, width: 800, height: 300))
    static let withSheet = CGSize(width: 800, height: 332)
    static let sheetPart = CGRect(x: 250, y: 0, width: 300, height: 240)
    /// 200 points out on the left, and 160 above.
    static let child = WindowCut.Other(id: 3, bounds: CGRect(x: 50, y: 118, width: 200, height: 150))
    static let withChild = CGSize(width: 500, height: 400)
    static let childPart = CGRect(x: 200, y: 160, width: 300, height: 240)
    /// Another window of the app, which isn't attached, so isn't filmed.
    static let second = WindowCut.Other(id: 4, bounds: CGRect(x: 100, y: 200, width: 700, height: 500))

    /// The windows on screen and what the stream was asked for.
    final class Screen: Sendable {
        let cut = WindowCut()
        private let state: Mutex<(seen: WindowCut.Seen?, looks: Int, asks: [CGRect?])>

        init(_ others: [WindowCut.Other] = []) {
            state = Mutex((WindowCut.Seen(window: window, others: others), 0, []))
            start()
        }

        func start() {
            cut.start { [self] in
                state.withLock {
                    $0.looks += 1
                    return $0.seen
                }
            } change: { [self] part in
                state.withLock { $0.asks.append(part) }
            }
        }

        var others: [WindowCut.Other] {
            get { state.withLock { $0.seen?.others ?? [] } }
            set { state.withLock { $0.seen?.others = newValue } }
        }
        var frame: CGRect {
            get { state.withLock { $0.seen?.window ?? .null } }
            set { state.withLock { $0.seen?.window = newValue } }
        }
        var looks: Int { state.withLock { $0.looks } }
        var asks: [CGRect?] { state.withLock { $0.asks } }

        func takes(_ size: CGSize, at milliseconds: Int64) -> Bool {
            cut.takes(size, at: milliseconds * 1_000_000)
        }

        func leavesTheScreen() { state.withLock { $0.seen = nil } }

        /// Whether the stream was asked for something else then.
        @discardableResult func idles(at milliseconds: Int64) -> Bool {
            let before = asks.count
            cut.idled(at: milliseconds * 1_000_000)
            return asks.count > before
        }

        /// A picture that was asked for, since the stream sent none.
        func takesPicture(at milliseconds: Int64) -> Bool { cut.takesPicture(at: milliseconds * 1_000_000) }

        /// What the stream films once it has answered.
        @discardableResult func answers(at milliseconds: Int64, refused: Bool = false) -> CGRect? {
            cut.answered(at: milliseconds * 1_000_000, refused: refused)
        }
    }

    @Test func allOfTheWindowIsFilmedWithoutLookingTwice() {
        let screen = Screen([Self.second])
        for frame in 0..<100 { #expect(screen.takes(Self.window.size, at: Int64(frame) * 16)) }
        #expect(screen.asks.isEmpty && screen.looks == 1)
    }

    @Test func aSheetThatReachesOutIsCutOff() {
        let screen = Screen([Self.second])
        #expect(screen.takes(Self.window.size, at: 0))
        screen.others = [Self.sheet, Self.second]
        #expect(!screen.takes(Self.withSheet, at: 16))
        #expect(screen.asks == [Self.sheetPart])
        // Frames from before the answer, and from just after it.
        #expect(!screen.takes(Self.withSheet, at: 32))
        screen.answers(at: 50)
        #expect(!screen.takes(Self.withSheet, at: 60))
        #expect(screen.takes(Self.window.size, at: 70))
        for frame in 5..<100 { #expect(screen.takes(Self.window.size, at: Int64(frame) * 16)) }
        #expect(screen.asks.count == 1)
        #expect(screen.cut.oddFrames == 0)
        // At most 20 times a second.
        #expect(screen.looks < 40)
    }

    /// The system can go on filming a part as large as it was after the sheet has gone.
    @Test func theCutStaysAfterASheetUntilAFrameIsOfAnotherSize() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        screen.others = []
        #expect(screen.takes(Self.window.size, at: 200))
        #expect(screen.asks.count == 1)
        // Now only the window is filmed, and the part reaches past it.
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 300))
        #expect(screen.asks.count == 2 && screen.asks.last == .some(nil))
        #expect(!screen.takes(Self.window.size, at: 320))
        screen.answers(at: 330)
        // It may still show the part.
        #expect(!screen.takes(Self.window.size, at: 340))
        #expect(screen.takes(Self.window.size, at: 400))
        #expect(screen.asks.count == 2)
    }

    /// The last frame of a still window can show a sheet that has gone since.
    @Test func aStillWindowIsFilmedAgainOnceTheSheetHasGone() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        for time in stride(from: 50, to: 500, by: 16) { screen.idles(at: Int64(time)) }
        #expect(screen.asks.count == 1)
        screen.others = []
        screen.idles(at: 510)
        screen.idles(at: 600)
        #expect(screen.asks == [Self.sheetPart, nil])
        screen.answers(at: 620)
        // As large as it was, so it is cut as before, and that is the end of it.
        #expect(!screen.takes(Self.withSheet, at: 680))
        screen.answers(at: 700)
        #expect(screen.takes(Self.window.size, at: 710))
        for time in stride(from: 720, to: 2_000, by: 16) { screen.idles(at: Int64(time)) }
        #expect(screen.asks == [Self.sheetPart, nil, Self.sheetPart])
    }

    /// The one frame a still window sends after a change can come too early to be sure of.
    @Test func aStillWindowIsCutAgainOnceAnotherWindowHasOpened() {
        let screen = Screen([Self.child])
        #expect(!screen.takes(Self.withChild, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        screen.others = [Self.child, Self.second]
        #expect(screen.idles(at: 200))
        #expect(!screen.takes(Self.withChild, at: 215))
        screen.answers(at: 220)
        #expect(!screen.idles(at: 240))
        #expect(screen.idles(at: 280))
        #expect(screen.asks == [Self.childPart, nil, Self.childPart])
        screen.answers(at: 300)
        #expect(screen.takes(Self.window.size, at: 310))
        for time in stride(from: 320, to: 2_000, by: 16) { #expect(!screen.idles(at: Int64(time))) }
    }

    /// It doesn't say how much it shows.
    @Test func aPictureThatWasAskedForIsOnlyTakenOnceItIsClearWhatItShows() {
        let screen = Screen([Self.child])
        // A recording needs its first picture, whatever it shows.
        #expect(screen.takesPicture(at: 0))
        #expect(!screen.takes(Self.withChild, at: 10))
        #expect(!screen.takesPicture(at: 20))
        screen.answers(at: 30)
        #expect(screen.takesPicture(at: 300))
        // Another window opens, so all of it is filmed, with no frame yet.
        screen.others = [Self.child, Self.second]
        #expect(!screen.takesPicture(at: 400))
        #expect(screen.asks == [Self.childPart, nil])
        screen.answers(at: 420)
        #expect(!screen.takesPicture(at: 700))
        #expect(!screen.takes(Self.withChild, at: 720))
        #expect(!screen.takesPicture(at: 730))
        screen.answers(at: 740)
        #expect(screen.takesPicture(at: 1_000))
        #expect(screen.asks == [Self.childPart, nil, Self.childPart])
    }

    /// On a busy Mac a picture can take a while, and show the cut of a sheet that has gone since.
    @Test func aPictureIsNotTakenOnTheWordOfTheLastLook() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        #expect(!screen.idles(at: 300))
        screen.others = []
        #expect(!screen.takesPicture(at: 310))
        #expect(screen.asks == [Self.sheetPart, nil])
    }

    /// It can have been asked for during the change. The next one is taken once that has settled.
    @Test func aPictureIsNotTakenRightAfterTheStreamHasAnswered() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        screen.others = []
        #expect(!screen.takesPicture(at: 40))
        #expect(screen.asks == [Self.sheetPart])
        screen.others = [Self.sheet]
        #expect(screen.takesPicture(at: 290))
    }

    /// A window that opens has all filmed again. The attached one closes just then, and what is
    /// filmed seems to have stayed as large as it was, so the part before is asked for.
    static func afterAnAttachedWindowClosedAsAnotherOpened() -> Screen {
        let screen = Screen([child])
        #expect(!screen.takes(withChild, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(window.size, at: 100))
        screen.others = [child, second]
        #expect(screen.idles(at: 300))
        #expect(!screen.takes(withChild, at: 320))
        screen.answers(at: 330)
        screen.others = [second]
        #expect(screen.idles(at: 390))
        #expect(screen.asks == [childPart, nil, childPart])
        return screen
    }

    /// It was larger for a moment only. The one frame that shows it comes before the stream's
    /// answer has settled, and a still window sends no other.
    @Test(arguments: [true, false]) func aPartThatTurnsOutWrongIsGivenUpInAStillWindow(_ isIdle: Bool) {
        let screen = Self.afterAnAttachedWindowClosedAsAnotherOpened()
        // What is left of the window from 200, 160 on.
        #expect(!screen.takes(CGSize(width: 100, height: 80), at: 400))
        screen.answers(at: 410)
        if isIdle {
            #expect(screen.idles(at: 470))
        } else {
            #expect(!screen.takesPicture(at: 470))
        }
        #expect(screen.asks == [Self.childPart, nil, Self.childPart, nil])
        #expect(!screen.takes(Self.window.size, at: 480))
        screen.answers(at: 490)
        #expect(screen.takesPicture(at: 750))
    }

    /// Nothing on screen says that it is the right part, and a picture doesn't either.
    @Test func aPictureOfAPartThatNothingAccountsForIsNotTaken() {
        let screen = Self.afterAnAttachedWindowClosedAsAnotherOpened()
        #expect(screen.takes(Self.window.size, at: 400))
        screen.answers(at: 410)
        #expect(!screen.takesPicture(at: 660))
        #expect(screen.asks == [Self.childPart, nil, Self.childPart])
    }

    /// With no frame either, all is filmed again, or the closed window would stay in the recording.
    @Test func aPartThatNothingAccountsForAndNoFrameShowsIsGivenUp() {
        let screen = Self.afterAnAttachedWindowClosedAsAnotherOpened()
        screen.answers(at: 410)
        #expect(!screen.takesPicture(at: 660))
        #expect(screen.asks == [Self.childPart, nil, Self.childPart, nil])
        screen.answers(at: 690)
        #expect(screen.takesPicture(at: 950))
    }

    /// The window has grown, and the last frame to come is a late one of the smaller part.
    @Test func aLateFrameOfASmallerPartDoesNotEndALargerOne() {
        let screen = Screen([Self.child])
        #expect(!screen.takes(Self.withChild, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 100))
        screen.frame.size = CGSize(width: 360, height: 300)
        #expect(screen.idles(at: 300))
        #expect(!screen.takes(Self.window.size, at: 310))
        screen.answers(at: 330)
        #expect(!screen.idles(at: 400))
        #expect(screen.asks == [Self.childPart, CGRect(x: 200, y: 160, width: 360, height: 300)])
    }

    /// A frame from before the change is larger than the part, and says nothing about it.
    @Test func aFrameFromBeforeThePartDoesNotEndIt() {
        let screen = Screen([Self.child])
        #expect(!screen.takes(Self.withChild, at: 0))
        #expect(!screen.takes(Self.withChild, at: 20))
        screen.answers(at: 30)
        #expect(!screen.idles(at: 100))
        #expect(screen.takesPicture(at: 290))
    }

    @Test func aWindowWithNothingAttachedIsNotLookedAtWhileItIsStill() {
        let screen = Screen([Self.second])
        #expect(screen.takes(Self.window.size, at: 0))
        for time in stride(from: 16, to: 1_000, by: 16) { screen.idles(at: Int64(time)) }
        #expect(screen.looks == 1 && screen.asks.isEmpty)
    }

    @Test func aSizeThatNoWindowAccountsForAnyMoreIsCutAsBefore() {
        let screen = Screen([Self.sheet])
        _ = screen.takes(Self.withSheet, at: 0)
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        // The sheet has gone and another window has come, so all of it is looked at again.
        screen.others = [Self.second]
        #expect(!screen.takes(Self.window.size, at: 200))
        screen.answers(at: 230)
        #expect(!screen.takes(Self.withSheet, at: 300))
        #expect(screen.asks == [Self.sheetPart, nil, Self.sheetPart])
        screen.answers(at: 320)
        #expect(screen.takes(Self.window.size, at: 330) && screen.takes(Self.window.size, at: 500))
        #expect(screen.asks.count == 3)
    }

    @Test func anAttachedWindowThatMovesIsCutAnew() {
        let screen = Screen([Self.child])
        #expect(!screen.takes(Self.withChild, at: 0))
        #expect(screen.asks == [Self.childPart])
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        // The window is dragged, and takes the attached one along. The other one stays.
        screen.others = [Self.child, Self.second]
        #expect(!screen.takes(Self.window.size, at: 100))
        screen.answers(at: 130)
        #expect(!screen.takes(Self.withChild, at: 200))
        screen.answers(at: 230)
        #expect(screen.takes(Self.window.size, at: 240))
        screen.frame = Self.window.offsetBy(dx: 70, dy: -20)
        var child = Self.child
        child.bounds = child.bounds.offsetBy(dx: 70, dy: -20)
        screen.others = [child, Self.second]
        #expect(screen.takes(Self.window.size, at: 400))
        #expect(screen.asks.count == 3)
        // Only the attached one moves.
        child.bounds.origin.x -= 30
        screen.others = [child, Self.second]
        #expect(!screen.takes(Self.window.size, at: 500))
        #expect(screen.asks.count == 4 && screen.asks.last == Self.childPart.offsetBy(dx: 30, dy: 0))
        // Frames of the part before are the same size.
        #expect(!screen.takes(Self.window.size, at: 510))
        screen.answers(at: 520)
        #expect(!screen.takes(Self.window.size, at: 540))
        #expect(screen.takes(Self.window.size, at: 580))
        #expect(screen.asks.count == 4)
    }

    @Test func aWindowThatIsResizedWithAnotherAttachedIsRecordedAllTheWhile() {
        let screen = Screen([Self.child])
        #expect(!screen.takes(Self.withChild, at: 0))
        screen.answers(at: 20)
        #expect(screen.takes(Self.window.size, at: 30))
        var filmed = Self.window.size
        for step in 1..<60 {
            let now = 100 + Int64(step) * 16
            screen.frame = CGRect(origin: Self.window.origin, size: CGSize(width: 300 + 5 * step, height: 240))
            #expect(screen.takes(filmed, at: now))
            // The stream answers every other frame.
            if step.isMultiple(of: 2), let part = screen.asks.last.flatMap({ $0 }), part.size != filmed {
                screen.answers(at: now)
                filmed = part.size
            }
        }
        #expect(screen.takes(filmed, at: 1_200))
        screen.answers(at: 1_210)
        #expect(screen.takes(screen.frame.size, at: 1_300))
        // Never all of it, which would show the window smaller.
        #expect(screen.asks.allSatisfy { $0?.origin == Self.childPart.origin })
        #expect(screen.asks.last??.size == screen.frame.size)
    }

    @Test func aWindowThatIsResizedIsRecordedAllTheWhile() {
        let screen = Screen([Self.second])
        #expect(screen.takes(Self.window.size, at: 0))
        for step in 1..<60 {
            screen.frame = CGRect(origin: Self.window.origin, size: CGSize(width: 300 + 5 * step, height: 240))
            // The window is a little further on than the frame.
            #expect(screen.takes(CGSize(width: 300 + 5 * (step - 1), height: 240), at: Int64(step) * 16))
        }
        #expect(screen.takes(CGSize(width: 595, height: 240), at: 1_000))
        #expect(screen.asks.isEmpty)
        // At most 20 times a second.
        #expect(screen.looks <= 22)
    }

    /// The frame with the sheet is the last, and comes too soon after one of another size.
    @Test func aSheetThatOpensRightAfterAResizeIsCutOff() {
        let screen = Screen()
        #expect(screen.takes(CGSize(width: 330, height: 240), at: 0))
        #expect(screen.takes(Self.window.size, at: 100))
        screen.others = [Self.sheet]
        #expect(screen.takes(Self.withSheet, at: 116))
        #expect(!screen.idles(at: 132))
        #expect(screen.idles(at: 160))
        #expect(screen.asks == [Self.sheetPart])
    }

    /// A stream that never answers or refuses leaves the picture as the system sends it.
    @Test func framesAreNotHeldForLong() {
        let silent = Screen([Self.sheet])
        #expect(!silent.takes(Self.withSheet, at: 0) && !silent.takes(Self.withSheet, at: 490))
        // Given up once, until there is an answer.
        for time in stride(from: 510, to: 10_000, by: 16) { #expect(silent.takes(Self.withSheet, at: Int64(time))) }
        #expect(silent.asks.count == 1)
        silent.answers(at: 10_000)
        #expect(silent.takes(Self.withSheet, at: 10_010) && silent.takes(Self.window.size, at: 10_060))

        let refusing = Screen([Self.sheet])
        #expect(!refusing.takes(Self.withSheet, at: 0))
        refusing.answers(at: 30, refused: true)
        #expect(refusing.takes(Self.withSheet, at: 40) && refusing.takes(Self.withSheet, at: 1_000))
        #expect(refusing.asks.count == 1)
        #expect(!refusing.takes(Self.withSheet, at: 1_100))
        #expect(refusing.asks.count == 2)
        // They are counted, also once the recording is over.
        #expect(silent.cut.oddFrames == 595 && refusing.cut.oddFrames == 2)
        refusing.cut.end()
        #expect(refusing.cut.oddFrames == 2)
    }

    @Test func twoAttachedWindowsAccountForTheSizeTogether() {
        let right = WindowCut.Other(id: 5, bounds: CGRect(x: 500, y: 300, width: 150, height: 50))
        let seen = WindowCut.Seen(window: Self.window, others: [Self.second, right, Self.child])
        let found = WindowCut.part(of: CGSize(width: 600, height: 400), seen)
        #expect(found?.part == Self.childPart && found?.attached.map(\.id) == [5, 3])
        #expect(WindowCut.part(of: CGSize(width: 640, height: 400), seen) == nil)
    }

    @Test func aSizeThatTwoPlacesAccountForIsLeftAlone() {
        let left = WindowCut.Other(id: 5, bounds: CGRect(x: 190, y: 300, width: 100, height: 100))
        let right = WindowCut.Other(id: 6, bounds: CGRect(x: 510, y: 300, width: 100, height: 100))
        let inside = WindowCut.Other(id: 7, bounds: CGRect(x: 190, y: 350, width: 80, height: 20))
        let size = CGSize(width: 360, height: 240)
        #expect(WindowCut.part(of: size, .init(window: Self.window, others: [right, left])) == nil)
        // These two put the window in the same place.
        #expect(WindowCut.part(of: size, .init(window: Self.window, others: [inside, left]))?.part?.minX == 60)
    }

    /// A sheet that grew while it was cut off, and after which as much is filmed as before.
    @Test func theSizeThatStaysIsTheNewestOne() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        var sheet = Self.sheet
        sheet.bounds.size.height += 100
        screen.others = [sheet]
        #expect(!screen.takes(Self.window.size, at: 200))
        screen.answers(at: 220)
        #expect(screen.takes(Self.window.size, at: 280))
        screen.others = []
        #expect(screen.idles(at: 400))
        screen.answers(at: 420)
        #expect(!screen.takes(CGSize(width: 800, height: 432), at: 480))
        #expect(screen.asks == [Self.sheetPart, Self.sheetPart, nil, Self.sheetPart])
    }

    /// Frames that never have the window's size, whatever is asked for.
    @Test func aPartThatNeverShowsTheWindowIsNotAskedForAgainAndAgain() {
        let screen = Screen([Self.sheet])
        var held = 0
        var asked = 0
        for time in stride(from: 0, to: 20_000, by: 16) {
            let isCut = screen.asks.last.flatMap { $0 } != nil
            let size = isCut ? CGSize(width: 303, height: 243) : Self.withSheet
            if !screen.takes(size, at: Int64(time)) { held += 1 }
            if screen.asks.count > asked {
                asked = screen.asks.count
                screen.answers(at: Int64(time) + 8)
            }
        }
        // After 1, 2, 4, 8 and 16 seconds.
        #expect(asked <= 10 && held <= 50, "\(asked) changes, \(held) held")
    }

    /// It sends no frame after the refusal, so what was known before counts.
    @Test func aStillWindowIsCutOnceTheWaitAfterARefusalIsOver() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30, refused: true)
        #expect(screen.takesPicture(at: 300))
        for time in stride(from: 310, to: 1_030, by: 16) { #expect(!screen.idles(at: Int64(time))) }
        #expect(screen.idles(at: 1_040))
        screen.answers(at: 1_060, refused: true)
        // Twice as long, and with a frame meanwhile.
        #expect(screen.takes(Self.withSheet, at: 2_000))
        #expect(!screen.idles(at: 3_050))
        #expect(screen.idles(at: 3_070))
        screen.answers(at: 3_090)
        #expect(screen.takes(Self.window.size, at: 3_100))
        #expect(screen.asks == [Self.sheetPart, Self.sheetPart, Self.sheetPart])
    }

    /// The part wasn't wrong then, only late.
    @Test func aSheetThatGoesBeforeTheFirstFrameOfItsPartIsNoFailure() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        screen.others = []
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 100))
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 116))
        screen.answers(at: 120)
        // As large as it was.
        #expect(!screen.takes(Self.withSheet, at: 180))
        #expect(screen.asks == [Self.sheetPart, nil, Self.sheetPart])
        screen.answers(at: 200)
        #expect(screen.takes(Self.window.size, at: 210))
    }

    @Test func theFramesOfAWrongPartAreHeldUntilAllIsFilmedAgain() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 100))
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 116))
        screen.answers(at: 120)
        #expect(screen.takes(Self.withSheet, at: 180) && screen.takes(Self.withSheet, at: 1_000))
        #expect(screen.asks == [Self.sheetPart, nil])
        #expect(!screen.takes(Self.withSheet, at: 1_110))
        #expect(screen.asks.count == 3)
    }

    /// The stream films the part after all, and then the sheet goes.
    @Test func aPartThatIsFilmedLateIsNoticedOnceItCutsTheWindow() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 10_000, refused: true)
        #expect(screen.takes(Self.window.size, at: 11_100))
        screen.others = []
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 12_000))
        #expect(screen.asks == [Self.sheetPart, nil])
        screen.answers(at: 12_020)
        #expect(screen.takes(Self.window.size, at: 12_080))
    }

    /// Only the window is filmed then, and the part reaches past it.
    @Test func aSheetThatGoesWhileTheWindowIsOnAnotherSpaceIsNoticed() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        screen.leavesTheScreen()
        #expect(screen.takes(Self.window.size, at: 200))
        #expect(!screen.takes(CGSize(width: 50, height: 240), at: 300))
        #expect(screen.asks == [Self.sheetPart, nil])
        screen.answers(at: 320)
        #expect(screen.takes(Self.window.size, at: 400))
    }

    /// A change that is refused leaves what was known of the one before.
    @Test func aRefusedChangeIsAskedForAgain() {
        let screen = Screen([Self.child])
        #expect(!screen.takes(Self.withChild, at: 0))
        screen.answers(at: 30)
        #expect(screen.takes(Self.window.size, at: 40))
        var child = Self.child
        child.bounds.origin.x -= 30
        screen.others = [child]
        #expect(!screen.takes(Self.window.size, at: 200))
        #expect(screen.answers(at: 220, refused: true) == Self.childPart)
        #expect(screen.takes(Self.window.size, at: 600))
        #expect(!screen.takes(Self.window.size, at: 1_300))
        #expect(screen.asks.count == 3 && screen.asks.last == Self.childPart.offsetBy(dx: 30, dy: 0))
    }

    /// The frame that was held back can be the last for a while.
    @Test func aFrameLongAfterTheLastThatWasHeldBackIsHeldToo() {
        let screen = Screen([Self.sheet])
        #expect(!screen.takes(Self.withSheet, at: 0))
        screen.answers(at: 30)
        // The sheet moves, much later.
        var sheet = Self.sheet
        sheet.bounds.origin.x -= 30
        screen.others = [sheet]
        #expect(!screen.takes(Self.window.size, at: 10_000))
        #expect(screen.asks == [Self.sheetPart, Self.sheetPart.offsetBy(dx: 30, dy: 0)])
    }

    @Test func nothingIsHeldBackAfterTheEnd() {
        let screen = Screen([Self.sheet])
        screen.cut.end()
        #expect(screen.takes(Self.withSheet, at: 0))
        // A start that was given up can still get this far.
        screen.start()
        #expect(screen.takes(Self.withSheet, at: 100))
        #expect(screen.looks == 0)
    }
}
