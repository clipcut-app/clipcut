import Foundation

/// Where golden pictures are kept, and where a frame that differs from its golden picture
/// is left for a person to look at.
struct GoldenFolder {
    /// The pictures frames are compared with.
    var goldens: URL
    /// Where a frame that differs is written as a new golden picture. `nil` unless
    /// `CLIPCUT_RECORD_GOLDENS=1`.
    var recorded: URL?
    /// Where a frame that differs is written with its golden picture and their difference.
    var failures: URL

    /// The pictures built into the test bundle. New ones are recorded into the source folder,
    /// and failures go to `CLIPCUT_GOLDEN_FAILURES`, or `.build/golden-failures` without it.
    static let standard: GoldenFolder = {
        let environment = ProcessInfo.processInfo.environment
        let sources = URL(filePath: #filePath).deletingLastPathComponent()
        let package = sources.deletingLastPathComponent().deletingLastPathComponent()
        return GoldenFolder(
            goldens: Bundle.module.resourceURL!.appending(path: "Goldens"),
            recorded: environment["CLIPCUT_RECORD_GOLDENS"] == "1" ? sources.appending(path: "Goldens") : nil,
            failures: environment["CLIPCUT_GOLDEN_FAILURES"].map { URL(filePath: $0) }
                ?? package.appending(path: ".build/golden-failures"))
    }()

    /// Compares a frame with the golden picture of that name.
    ///
    /// Returns `nil` when no pixel differs by more than ``GoldenImage/threshold``. Otherwise
    /// it writes `<name>.actual.png`, and `<name>.expected.png` and `<name>.diff.png` when
    /// there is a golden picture of the same size, and returns a sentence for the test's
    /// failure. When recording, a frame that differs replaces its golden picture instead,
    /// and the sentence says so: a run that records never passes, so one cannot pass for
    /// a test run by mistake.
    func mismatch(of actual: GoldenImage, named name: String) throws -> String? {
        let files = FileManager.default
        let pictures = ["actual", "expected", "diff"].map { failures.appending(path: "\(name).\($0).png") }
        for picture in pictures { try? files.removeItem(at: picture) }

        let golden = goldens.appending(path: "\(name).png")
        var expected: GoldenImage?
        var comparison: GoldenImage.Comparison?
        let problem: String
        if files.fileExists(atPath: golden.path) {
            let picture = try GoldenImage(contentsOf: golden)
            expected = picture
            comparison = actual.compare(to: picture)
            if let comparison {
                if comparison.differentPixels == 0 { return nil }
                let count = comparison.differentPixels
                let worst = (comparison.worst * 10).rounded() / 10
                problem =
                    "\(count) \(count == 1 ? "pixel differs" : "pixels differ") from the golden picture, "
                    + "the worst by ΔE \(worst) at (\(comparison.worstX), \(comparison.worstY))"
            } else {
                problem =
                    "the frame is \(actual.width) x \(actual.height) and the golden picture is "
                    + "\(picture.width) x \(picture.height)"
            }
        } else {
            problem = "there is no golden picture"
        }

        if let recorded {
            try files.createDirectory(at: recorded, withIntermediateDirectories: true)
            try actual.write(to: recorded.appending(path: "\(name).png"))
            return "\(name): \(problem). The frame is now the golden picture. Look at it, then run again "
                + "without CLIPCUT_RECORD_GOLDENS."
        }
        try files.createDirectory(at: failures, withIntermediateDirectories: true)
        try actual.write(to: pictures[0])
        try expected?.write(to: pictures[1])
        try comparison?.diff.write(to: pictures[2])
        return "\(name): \(problem). Pictures are in \(failures.path). "
            + "If the change is meant, record new golden pictures as Goldens/README.md says."
    }
}
