import ClipCutCore
import Foundation
import Testing

@testable import ClipCutCommandLine

@Suite struct RenderCommandTests {
    @Test func readsTheTimeAndThePicture() throws {
        let arguments = ["demo.clipcut", "--at", "1.25", "--out", "frames/a.png"]
        let request = try CommandLineTool().renderRequest(arguments[...])
        #expect(request.project == "demo.clipcut" && request.out == "frames/a.png")
        #expect(request.time == MediaTime(seconds: 1.25))
    }

    @Test(arguments: [
        ["demo.clipcut"], ["demo.clipcut", "--at", "1"], ["demo.clipcut", "--out", "a.png"],
        ["--at", "1", "--out", "a.png"], ["demo.clipcut", "--at", "-1", "--out", "a.png"],
        ["demo.clipcut", "--at", "nan", "--out", "a.png"], ["demo.clipcut", "--at", "1e300", "--out", "a.png"],
        ["demo.clipcut", "--at", "soon", "--out", "a.png"], ["demo.clipcut", "--at", "1", "--out", "a.jpg"],
        ["demo.clipcut", "more", "--at", "1", "--out", "a.png"],
    ])
    func anythingElseIsAUsageError(arguments: [String]) async {
        var tool = CommandLineTool()
        #expect(await tool.run(["render"] + arguments) == .usage)
        #expect(tool.standardError.contains("Run 'clipcut help' for usage."))
    }

    @Test func aNameIsTakenByAnythingUnderIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = CommandLineTool(workingDirectory: folder)
        let free = try tool.newFile(at: "a.png")
        #expect(free.name == "a.png" && free.file == folder.appendingPathComponent("a.png").standardizedFileURL)
        let above = try tool.newFile(at: "sub/../a.png")
        #expect(above.name == above.file.path && above.file == free.file)
        try Data().write(to: free.file)
        let link = folder.appendingPathComponent("link.png").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "gone.png")
        for name in ["a.png", "link.png"] {
            let error = #expect(throws: ToolError.self) { try tool.newFile(at: name) }
            #expect(error?.description == "\(name) already exists")
        }
    }

    #if os(macOS)
        @Test func savesAPictureOfAMomentInTheVideo() async throws {
            try await ExportCommandTests().withRecording(frames: 15) { folder in
                var tool = CommandLineTool(workingDirectory: folder)
                #expect(
                    await tool.run(["render", "demo.clipcut", "--at", "0.2", "--out", "a.png"]) == .success,
                    "\(tool.standardError)")
                #expect(tool.standardOutput == "Saved a.png, 320x180\n")
                let file = folder.appendingPathComponent("a.png")
                let saved = try Data(contentsOf: file)
                #expect(saved.starts(with: [0x89, 0x50, 0x4E, 0x47]))

                #expect(await tool.run(["render", "demo.clipcut", "--at", "0.3", "--out", "a.png"]) == .failure)
                #expect(tool.standardError == "clipcut: a.png already exists\n")
                #expect(try Data(contentsOf: file) == saved)

                tool.standardError = ""
                #expect(await tool.run(["render", "demo.clipcut", "--at", "0.5", "--out", "b.png"]) == .failure)
                #expect(tool.standardError == "clipcut: --at 0.500s is not in the video, which is 0.500s long\n")
                let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
                #expect(names == ["a.png", "demo.clipcut"])
            }
        }
    #else
        @Test func saysThatItNeedsMacOS() async {
            var tool = CommandLineTool()
            #expect(await tool.run(["render", "demo.clipcut", "--at", "1", "--out", "a.png"]) == .failure)
            #expect(tool.standardError == "clipcut: render needs macOS\n")
        }
    #endif
}
