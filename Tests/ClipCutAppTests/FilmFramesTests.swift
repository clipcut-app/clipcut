import AVFoundation
import ClipCutCore
import Testing

@testable import ClipCutApp

/// Reads the film's frames from a real movie: 20 frames at 10 FPS, frame `i` a flat grey
/// of `i × 12`.
@MainActor @Suite(.movieTurn) struct FilmFramesTests {
    let movieURL: URL

    init() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "FilmFramesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        movieURL = folder.appendingPathComponent("screen.mov")
        try await PreviewMovieTests.writeMovie(to: movieURL)
    }

    /// Counts how often the movie's file is asked for.
    @MainActor final class Asked {
        var times = 0
    }

    func time(_ milliseconds: Int) -> MediaTime { .milliseconds(Int64(milliseconds)) }

    func place(_ moment: Int, earliest: Int? = nil, uncutFrom: Int = 0) -> FilmFramePlace {
        let (moment, earliest) = (time(moment), time(earliest ?? moment))
        return FilmFramePlace(
            x: 0, width: 68, moment: moment, earliest: earliest, near: moment...moment, uncutFrom: time(uncutFrom))
    }

    /// Tells `frames` of a view and waits until its frames are read, and no try is left.
    func show(_ places: [FilmFramePlace], in frames: FilmFrames, asked: Asked? = nil, file: URL? = nil) async {
        frames.show(places) { [movieURL] in
            asked?.times += 1
            return file ?? movieURL
        }
        await settle(frames)
    }

    func settle(_ frames: FilmFrames) async {
        while let task = frames.reading ?? frames.pausing { await task.value }
    }

    /// Reads from the movie, except for as many times as told, when nothing is read.
    @MainActor final class Unsteady {
        var failures: Int
        /// Where each picture is said to be from, in place of where it is.
        var from: CMTime?
        var reads = 0
        /// Given in place of the picture for as many times as told.
        var empties = 0

        init(failures: Int) { self.failures = failures }

        func read(_ time: CMTime, with generator: AVAssetImageGenerator) async -> FilmFrames.Read? {
            reads += 1
            guard failures == 0 else {
                failures -= 1
                return nil
            }
            let got = await FilmFrames.read(time, with: generator)
            guard empties == 0 else {
                empties -= 1
                return got.map { FilmFrames.Read(image: FilmFramesTests.picture(alpha: 0), from: $0.from) }
            }
            return got.map { FilmFrames.Read(image: $0.image, from: from ?? $0.from) }
        }
    }

    func frames(reading unsteady: Unsteady) -> FilmFrames {
        FilmFrames(pause: .milliseconds(1)) { await unsteady.read($0, with: $1) }
    }

    /// The grey in the middle of a picture, in the picture's own colours: the movie's
    /// greys are written as they are, and a turn into other colours would move them.
    func grey(of image: CGImage) throws -> Int {
        var pixel = [UInt8](repeating: 0, count: 4)
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let space = try #require(own ?? CGColorSpace(name: CGColorSpace.sRGB))
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(
                CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            // The whole picture is drawn around the one pixel, so its middle lands on it.
            let (width, height) = (Double(image.width), Double(image.height))
            context.draw(image, in: CGRect(x: 0.5 - width / 2, y: 0.5 - height / 2, width: width, height: height))
        }
        return Int(pixel[1])
    }

    @Test func eachPlaceGetsTheFrameOfItsMomentNoTallerThanItIsDrawnAt2x() async throws {
        let frames = FilmFrames()
        // Two places with one moment are one read.
        await show([place(0), place(500), place(500), place(1500)], in: frames)
        #expect(frames.pictures.count == 3)
        #expect(frames.reading == nil)
        for (moment, index) in [(0, 0), (500, 5), (1500, 15)] {
            let image = try #require(frames.pictures[time(moment)]?.image)
            let grey = try grey(of: image)
            #expect(abs(grey - PreviewMovieTests.grey(ofFrame: index)) <= 6, "frame \(index) read as \(grey)")
            #expect(image.height == 84)
            #expect(image.width == 84)
        }
    }

    @Test func framesAreReadOnAfterTheRecordingIsRenamed() async throws {
        let frames = FilmFrames()
        await show([place(0)], in: frames)
        let folder = movieURL.deletingLastPathComponent()
        let renamed = folder.deletingLastPathComponent().appendingPathComponent("FilmFramesTests-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: folder, to: renamed)
        await show([place(0), place(700), place(1500)], in: frames, file: renamed.appendingPathComponent("screen.mov"))
        for (moment, index) in [(700, 7), (1500, 15)] {
            let grey = try grey(of: try #require(frames.pictures[time(moment)]?.image))
            #expect(abs(grey - PreviewMovieTests.grey(ofFrame: index)) <= 6, "frame \(index) read as \(grey)")
        }
    }

    @Test func aMomentBetweenTwoFramesShowsTheOneBeforeIt() async throws {
        let frames = FilmFrames()
        await show([place(1250)], in: frames)
        let image = try #require(frames.pictures[time(1250)]?.image)
        let grey = try grey(of: image)
        #expect(abs(grey - PreviewMovieTests.grey(ofFrame: 12)) <= 6, "read as \(grey)")
    }

    @Test func aTrackThatStartsLateShowsTheFrameOfEachMomentOfTheRecording() async throws {
        let outside = AVURLAsset(url: movieURL)
        let whole = CMTimeRange(start: .zero, duration: try await outside.load(.duration))
        let late = movieURL.deletingLastPathComponent().appendingPathComponent("late.mov")
        let movie = try AVMutableMovie(settingsFrom: nil, options: nil)
        movie.defaultMediaDataStorage = AVMediaDataStorage(url: late)
        try movie.insertTimeRange(whole, of: outside, at: CMTime(value: 500, timescale: 1000), copySampleData: true)
        try movie.writeHeader(to: late, fileType: .mov, options: .addMovieHeaderToDestination)
        let frames = FilmFrames()
        // Half a second in, the recording shows the movie's frame 2 at 0.7 s.
        await show([place(700), place(1500)], in: frames, file: late)
        for (moment, index) in [(700, 2), (1500, 10)] {
            let image = try #require(frames.pictures[time(moment)]?.image)
            let grey = try grey(of: image)
            #expect(abs(grey - PreviewMovieTests.grey(ofFrame: index)) <= 6, "frame \(index) read as \(grey)")
        }
    }

    @Test func aFrameIsReadAgainOnlyWhenALaterOneIsWanted() async throws {
        let frames = FilmFrames()
        let asked = Asked()
        // Any frame of the second and a half before 1.5 s can stand for it.
        await show([place(1500, earliest: 0)], in: frames, asked: asked)
        let loose = try #require(frames.pictures[time(1500)]?.image)
        // Asked for again in the same way, it is kept as it is.
        await show([place(1500, earliest: 0)], in: frames, asked: asked)
        #expect(frames.pictures[time(1500)]?.image === loose)
        // Zoomed in, only the frame of the moment will do.
        await show([place(1500)], in: frames, asked: asked)
        let exact = try #require(frames.pictures[time(1500)]?.image)
        let grey = try grey(of: exact)
        #expect(abs(grey - PreviewMovieTests.grey(ofFrame: 15)) <= 6, "read as \(grey)")
        // Read for the moment itself, it serves every view after.
        await show([place(1500, earliest: 700)], in: frames, asked: asked)
        await show([place(1500)], in: frames, asked: asked)
        #expect(frames.pictures[time(1500)]?.image === exact)
        // The movie is opened once.
        #expect(asked.times == 1)
    }

    @Test func picturesOutOfViewGoWhenThereAreMoreThanTheBudgetHolds() async throws {
        // An 84 × 84 picture is 28 KB or a little more: three fit, four do not.
        let frames = FilmFrames(budget: 100_000)
        await show([place(0), place(100), place(200)], in: frames)
        #expect(frames.pictures.count == 3)
        await show([place(200), place(300), place(400)], in: frames)
        #expect(Set(frames.pictures.keys) == [time(200), time(300), time(400)])
        // A view that is more than the budget by itself fills as far as it goes.
        let small = FilmFrames(budget: 50_000)
        await show([place(0), place(100), place(200), place(300)], in: small)
        #expect(Set(small.pictures.keys) == [time(0), time(100)])
    }

    @Test func aFrameThatCannotBeReadIsTriedAgainAndThenGivenUp() async throws {
        // The first two reads fail: one for each place. The next round reads both.
        let busy = Unsteady(failures: 2)
        let frames = frames(reading: busy)
        await show([place(0), place(500)], in: frames)
        #expect(Set(frames.pictures.keys) == [time(0), time(500)])
        #expect(busy.reads == 4)

        let broken = Unsteady(failures: .max)
        let empty = self.frames(reading: broken)
        for _ in 0..<2 { await show([place(0), place(500)], in: empty) }
        #expect(empty.pictures.isEmpty)
        #expect(broken.reads == 6)
        // Another earliest moment, as when the video is paused, is a new start.
        broken.failures = 0
        await show([place(500, earliest: 400)], in: empty)
        #expect(Set(empty.pictures.keys) == [time(500)])
    }

    /// A small picture in one colour: black, as see-through as `alpha` says.
    static func picture(alpha: Double) -> CGImage {
        let context = CGContext(
            data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        return context.makeImage()!
    }

    @Test func aFrameDecodedWithoutItsPictureIsReadAgain() async throws {
        #expect(FilmFrames.isEmpty(Self.picture(alpha: 0)))
        #expect(!FilmFrames.isEmpty(Self.picture(alpha: 1)))
        let decoder = Unsteady(failures: 0)
        decoder.empties = 1
        let frames = frames(reading: decoder)
        await show([place(500)], in: frames)
        #expect(decoder.reads == 2)
        let image = try #require(frames.pictures[time(500)]?.image)
        #expect(abs(try grey(of: image) - PreviewMovieTests.grey(ofFrame: 5)) <= 6)
    }

    @Test func aPictureFromFootageNowCutDoesNotShow() async throws {
        let unsteady = Unsteady(failures: 0)
        unsteady.from = .zero
        let frames = frames(reading: unsteady)
        func shown(at place: FilmFramePlace) -> CGImage? {
            var inOrder: [MediaTime]?
            return FilmPicture.shown(at: place, of: frames.pictures, inOrder: &inOrder)?.image
        }
        // Read while playing: from 0 s, for the moment at 1.5 s.
        await show([place(1500, earliest: 0)], in: frames)
        let loose = try #require(shown(at: place(1500)))
        // Paused, a picture from a little before is better than none.
        unsteady.failures = .max
        await show([place(1500)], in: frames)
        #expect(shown(at: place(1500)) === loose)
        // Now the piece starts at 1.4 s. The place is empty before its new read, and after
        // that failed, and until one works.
        let after = place(1500, earliest: 1400, uncutFrom: 1400)
        #expect(shown(at: after) == nil)
        await show([after], in: frames)
        #expect(shown(at: after) == nil)
        // Undone, the old one shows again. Cut a little further on, the new read works.
        #expect(shown(at: place(1500)) === loose)
        (unsteady.failures, unsteady.from) = (0, nil)
        let further = place(1500, earliest: 1450, uncutFrom: 1450)
        await show([further], in: frames)
        let new = try #require(shown(at: further))
        #expect(new !== loose)
    }

    @Test func aMovieThatOpensAtTheSecondTryIsRead() async throws {
        let frames = FilmFrames(pause: .milliseconds(1))
        let asked = Asked()
        frames.show([place(500)]) { [movieURL] in
            asked.times += 1
            if asked.times == 1 { throw CocoaError(.fileReadNoSuchFile) }
            return movieURL
        }
        await settle(frames)
        #expect(asked.times == 2)
        #expect(frames.pictures.count == 1)
    }

    @Test func aFileThatIsNoMovieLeavesThePlacesEmptyAndIsTriedThreeTimes() async throws {
        let text = movieURL.deletingLastPathComponent().appendingPathComponent("notes.mov")
        try Data("not a movie".utf8).write(to: text)
        let frames = FilmFrames(pause: .milliseconds(1))
        let asked = Asked()
        for _ in 0..<2 {
            await show([place(0)], in: frames, asked: asked, file: text)
        }
        #expect(frames.pictures.isEmpty)
        #expect(frames.reading == nil)
        #expect(asked.times == 3)
    }

    @Test func aMovieWhoseFramesAreInAnotherFileIsNotRead() async throws {
        let outside = AVURLAsset(url: movieURL)
        let whole = CMTimeRange(start: .zero, duration: try await outside.load(.duration))
        let inside = movieURL.deletingLastPathComponent().appendingPathComponent("reference.mov")
        let reference = try AVMutableMovie(settingsFrom: nil, options: nil)
        try reference.insertTimeRange(whole, of: outside, at: .zero, copySampleData: false)
        try reference.writeHeader(to: inside, fileType: .mov, options: .truncateDestinationToMovieHeaderOnly)
        let frames = FilmFrames(pause: .milliseconds(1))
        await show([place(0), place(500)], in: frames, file: inside)
        #expect(frames.pictures.isEmpty)
    }

    @Test func theMoviesFileHasToBeAPlainFileInsideThePackage() throws {
        let package = movieURL.deletingLastPathComponent()
        #expect(try PreviewMovie.file("screen.mov", in: package).lastPathComponent == "screen.mov")
        try FileManager.default.createDirectory(
            at: package.appendingPathComponent("folder.mov"), withIntermediateDirectories: false)
        #expect(throws: CocoaError(.fileReadNoSuchFile)) { try PreviewMovie.file("folder.mov", in: package) }
        #expect(throws: CocoaError(.fileReadNoSuchFile)) { try PreviewMovie.file("gone.mov", in: package) }
        #expect(throws: (any Error).self) { try PreviewMovie.file("../screen.mov", in: package) }
    }
}
