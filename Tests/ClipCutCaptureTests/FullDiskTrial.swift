import AVFoundation
import ClipCutCore
import CoreVideo
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// Records onto a small disk until it is full. Prints numbers only.
@Suite(.serialized) struct FullDiskTrial {
    struct Run: Sendable, CustomStringConvertible {
        var system: String
        var film: String
        /// Seconds from the start of finishing to filling the rest; nil fills it before.
        var after: Double?
        var description: String {
            "END \(system), \(film) film, full \(after.map { "\($0) s into" } ?? "before") finishing"
        }
    }

    static let runs: [Run] = ["ExFAT", "APFS", "HFS+"].flatMap { system in
        ["busy", "plain"].flatMap { film in
            [nil, 0, 0.5].map { Run(system: system, film: film, after: $0) }
        }
    }

    @Test(arguments: runs) func untilFull(_ run: Run) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "full-\(UUID().uuidString)")
        let mount = base.appending(path: "mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let image = base.appending(path: "disk.dmg")
        #expect(
            tool("/usr/bin/hdiutil", "create", "-size", "200m", "-fs", run.system, "-volname", "Full", image.path) == 0)
        #expect(tool("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", mount.path, image.path) == 0)
        defer {
            _ = tool("/usr/bin/hdiutil", "detach", "-force", mount.path)
            try? FileManager.default.removeItem(at: base)
        }
        // Leaves 40 MB, which the film doesn't need.
        fill(mount, leaving: 40 << 20, name: "first")
        let package = mount.appending(path: "Full.clipcut")
        let movie = package.appending(path: "media/screen.mov")
        let source = BusySource(
            inner: try SyntheticCaptureSource(
                .init(width: 1280, height: 720, framesPerSecond: 30, frameCount: 450, pacing: .realTime)),
            isBusy: run.film == "busy")
        let began = ContinuousClock.now
        let isDone = Atomic(false)
        // What is in the media folder, each time that changes from the end of the film on.
        let watching = Thread { [self] in
            var last: [String] = []
            while !isDone.load(ordering: .sequentiallyConsistent) {
                let folder = movie.deletingLastPathComponent().path
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? ["no folder"]).sorted()
                if names != last { say("\(run): at \(ContinuousClock.now - began) media has \(names), movie \(bytes(movie))") }
                last = names
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        watching.start()
        var watched = Recorder.Settings(dropsFramesWhenBusy: true)
        watched.whenMovieFinishes = { [self] in
            say("\(run): at \(ContinuousClock.now - began) finishing, movie \(bytes(movie)), free \(free(mount))")
            let work = { @Sendable in
                fill(mount, leaving: 0, name: "second")
                say("\(run): at \(ContinuousClock.now - began) full, free \(free(mount)), movie \(bytes(movie))")
            }
            guard let after = run.after else { return work() }
            Thread {
                Thread.sleep(forTimeInterval: after)
                work()
            }.start()
        }
        let settings = watched
        let ended = await Limited.run(for: .seconds(60)) { () async -> String in
            do {
                let outcome = try await Recorder.record(source, to: package, settings: settings)
                return "whole, \(outcome.project.timeline.sourceDuration.seconds) s"
            } catch {
                return "\(error)"
            }
        }
        say("\(run): after \(ContinuousClock.now - began) \(ended ?? "STILL RECORDING"), movie \(bytes(movie)), free \(free(mount))")
        if ended?.hasPrefix("whole") != true {
            do {
                let project = try await RecordingRecovery.recover(package)
                say("\(run): RECOVERED \(project.timeline.sourceDuration.seconds) s")
            } catch {
                say("\(run): NOT RECOVERED \(error)")
            }
        }
        say("\(run): plays \(await frames(movie).prefix(60)) frames")
        isDone.store(true, ordering: .sequentiallyConsistent)
    }

    private func fill(_ mount: URL, leaving: Int, name: String) {
        let filler = open(mount.appending(path: name).path, O_WRONLY | O_CREAT, 0o600)
        let block = [UInt8](repeating: 7, count: 8 << 20)
        var size = block.count
        while size >= 4096 {
            if free(mount) - size < leaving || write(filler, block, size) != size { size /= 2 }
        }
        fsync(filler)
        close(filler)
    }

    /// Decodes the whole movie.
    private func frames(_ url: URL) async -> String {
        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return "no" }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            reader.startReading()
            var count = 0
            while output.copyNextSampleBuffer() != nil { count += 1 }
            return "\(count) (\(reader.status == .completed ? "to the end" : "stopped: \(String(describing: reader.error))"))"
        } catch {
            return "no (\(error))"
        }
    }

    private func bytes(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? -1
    }

    private func say(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

    private func free(_ url: URL) -> Int {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return -1 }
        return Int(info.f_bavail) * Int(info.f_bsize)
    }

    private func tool(_ tool: String, _ arguments: String...) -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// Synthetic frames painted over with new noise each time, which no encoder makes small.
struct BusySource: CaptureSource {
    let inner: SyntheticCaptureSource
    let isBusy: Bool
    static let noise: [UInt8] = (0..<(8 << 20)).map { _ in .random(in: 0...255) }

    func start() async throws(CaptureError) -> Samples { Samples(inner: try await inner.start(), isBusy: isBusy) }
    func stop() async { await inner.stop() }

    struct Samples: AsyncSequence, Sendable {
        typealias Element = CaptureSample
        typealias Failure = CaptureError
        let inner: SyntheticCaptureSource.Samples
        let isBusy: Bool
        func makeAsyncIterator() -> Iterator { Iterator(inner: inner.makeAsyncIterator(), isBusy: isBusy) }

        struct Iterator: AsyncIteratorProtocol {
            var inner: SyntheticCaptureSource.Samples.AsyncIterator
            let isBusy: Bool
            mutating func next() async throws(CaptureError) -> CaptureSample? {
                let sample = try await inner.next()
                if isBusy, case .frame(let frame)? = sample { BusySource.paint(frame.pixelBuffer) }
                return sample
            }
        }
    }

    static func paint(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let size = min(CVPixelBufferGetDataSize(buffer), noise.count / 2)
        noise.withUnsafeBytes { _ = memcpy(base, $0.baseAddress! + Int.random(in: 0..<(noise.count / 2)), size) }
    }
}
