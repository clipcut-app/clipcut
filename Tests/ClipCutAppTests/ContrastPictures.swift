import AppKit
import ClipCutCore
import ClipCutDesign
import SwiftUI
import Testing

@testable import ClipCutApp

/// Trial only: prints what the tests drew themselves, with the setting off and on.
@MainActor @Suite(.serialized) struct ContrastPictures {
    func show(_ name: String, _ view: some View) throws {
        for (suffix, contrast) in [("off", ColorSchemeContrast.standard), ("on", .increased)] {
            let renderer = ImageRenderer(content: view.environment(\._colorSchemeContrast, contrast))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            let text = Array(png.base64EncodedString())
            print("PNGSTART \(name)-\(suffix)")
            for start in stride(from: 0, to: text.count, by: 3000) {
                print("PNG " + String(text[start..<min(start + 3000, text.count)]))
            }
            print("PNGEND")
        }
    }

    @Test func editor() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let package = folder.appendingPathComponent("Checkout flow.clipcut")
        var project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_000))
        project.timeline = Timeline(
                sourceDuration: .milliseconds(42_000),
                trim: TimeRange(start: .milliseconds(6_000), end: .milliseconds(36_000)),
                cuts: [Timeline.Cut(id: "cut-1", range: TimeRange(start: .milliseconds(15_000), end: .milliseconds(19_000)))])
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
        let model = EditorModel(try EditorPackage.open(package))
        let view = EditorView(
            model: model, timeline: TimelineModel(editor: model), inspector: InspectorModel(editor: model),
            chrome: EditorChrome(leadingInset: 84), onShowInFinder: {}, onShowFolder: {}
        )
        .frame(width: 1120, height: 760)
        try show("editor", view)
    }

    @Test func toolbar() throws {
        let model = RecorderToolbarModel(defaults: UserDefaults(suiteName: UUID().uuidString) ?? .standard)
        model.displayName = "Built-in Display"
        let off = RecorderToolbarModel(defaults: UserDefaults(suiteName: UUID().uuidString) ?? .standard)
        off.mode = .area
        func bar(_ model: RecorderToolbarModel) -> some View {
            RecordingToolbarView(model: model, onClose: {}, onRecord: {}, onMoved: {})
                .frame(width: ToolbarPlacement.barSize.width, height: ToolbarPlacement.barSize.height)
        }
        let all = VStack(alignment: .leading, spacing: 16) {
            bar(model)
            bar(off)
            StatusSlipView(
                model: model, message: .discardFailed(URL(filePath: "/tmp/a.clipcut"), moved: false), onButton: {}
            ).fixedSize()
            RecordingStripView(model: RecordingStripLayoutTests.model(.recording), actions: StripActions(), onMoved: {})
                .background(Color(Palette.bench300))
            CountdownView(current: 3)
        }
        .padding(24).background(Color(white: 0.35))
        try show("toolbar", all)
    }
}
