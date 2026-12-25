import ClipCutCore
import ClipCutExport
import Foundation
import Testing

/// `Exporter.loadPointerEvents`, called the way the editor calls it: from another module.
@Suite struct PointerEventsTests {
    let pointer = [
        InputEvent(time: .zero, kind: .move(x: 3, y: 4)),
        InputEvent(time: .milliseconds(500), kind: .press(.left, x: 3, y: 4)),
    ]

    /// A package folder with the events in `pointer.jsonl`, and a project that names that file.
    func makePackage(in folder: URL) throws -> (package: URL, project: Project) {
        let package = folder.appendingPathComponent("demo.clipcut")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try InputEventLog.encode(pointer).write(to: package.appendingPathComponent("pointer.jsonl"))
        var project = makeProject(width: 320, height: 180, duration: seconds(4))
        project.recording.events = "pointer.jsonl"
        return (package, project)
    }

    @Test func readsTheEventsWhateverTheZoomsAre() async throws {
        try await withTemporaryFolder { folder in
            let made = try makePackage(in: folder)
            let package = made.package
            var project = made.project
            // Zoom is off in a new project. The editor loads once and keeps the events.
            #expect(!project.zoom.isEnabled)
            #expect(Exporter.loadPointerEvents(of: project, in: package) == pointer)
            let range = TimeRange(start: seconds(1), end: seconds(2))
            project.zoom = ZoomSettings(isEnabled: true, regions: [ZoomRegion(id: "z", range: range, scale: 2)])
            #expect(Exporter.loadPointerEvents(of: project, in: package) == pointer)
        }
    }

    @Test func aProjectWithoutUsableEventsHasNone() async throws {
        try await withTemporaryFolder { folder in
            let made = try makePackage(in: folder)
            let package = made.package
            var project = made.project

            project.recording.events = nil
            #expect(Exporter.loadPointerEvents(of: project, in: package).isEmpty)
            project.recording.events = "missing.jsonl"
            #expect(Exporter.loadPointerEvents(of: project, in: package).isEmpty)

            // Outside the package, by path and through a link.
            let outside = folder.appendingPathComponent("outside.jsonl")
            try InputEventLog.encode(pointer).write(to: outside)
            project.recording.events = "../outside.jsonl"
            #expect(Exporter.loadPointerEvents(of: project, in: package).isEmpty)
            try FileManager.default.createSymbolicLink(
                at: package.appendingPathComponent("link.jsonl"), withDestinationURL: outside)
            project.recording.events = "link.jsonl"
            #expect(Exporter.loadPointerEvents(of: project, in: package).isEmpty)

            // Not an events file.
            try Data("not an events file".utf8).write(to: package.appendingPathComponent("pointer.jsonl"))
            project.recording.events = "pointer.jsonl"
            #expect(Exporter.loadPointerEvents(of: project, in: package).isEmpty)
        }
    }
}
