import Foundation
import Testing

@testable import ClipCutCore

@Suite struct StyleTests {
    let project = Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080), duration: .seconds(20))

    @Test func defaultsMatchTheDesign() {
        let style = Style()
        #expect(style.background == .solid(RGBAColor(red: 0x4A, green: 0x52, blue: 0x33)))
        #expect(style.cornerRadius == 10 / Style.referenceSize)
        #expect(Style.cornerRadiusRange.upperBound == 32 / Style.referenceSize)
        #expect(Style.cornerRadiusRange.lowerBound == 0)
        #expect(style.padding == 56 / Style.referenceSize)
        #expect(Style.paddingRange == 0...(128 / Style.referenceSize))
        #expect(project.validate().isEmpty)
    }

    @Test func cornerRadiusRangeEdges() throws {
        let top = Style.cornerRadiusRange.upperBound
        #expect(try project.applying(.setCornerRadius(0)).style.cornerRadius == 0)
        #expect(try project.applying(.setCornerRadius(top)).style.cornerRadius == top)
        #expect(throws: EditError.self) { try project.applying(.setCornerRadius(top.nextUp)) }
        #expect(throws: EditError.self) { try project.applying(.setCornerRadius(-0.001)) }

        var crafted = project
        crafted.style.cornerRadius = top.nextUp
        #expect(crafted.validate().map(\.path) == ["style.cornerRadius"])
    }

    @Test func paddingRangeEdges() throws {
        let top = Style.paddingRange.upperBound
        #expect(try project.applying(.setPadding(0)).style.padding == 0)
        #expect(try project.applying(.setPadding(top)).style.padding == top)
        #expect(throws: EditError.self) { try project.applying(.setPadding(top.nextUp)) }
        #expect(throws: EditError.self) { try project.applying(.setPadding(-0.001)) }
    }

    /// Messages show bounds rounded, and in design pixels for sizes, but the check
    /// itself still uses the exact bound.
    @Test func rangeMessagesShowRoundedBounds() {
        var edited = project
        edited.style.padding = Style.paddingRange.upperBound.nextUp
        edited.style.cornerRadius = Style.cornerRadiusRange.upperBound.nextUp
        edited.style.shadow = 2
        edited.cursor.scale = 0.25
        #expect(
            edited.validate() == [
                ProjectIssue("style.padding", "must be between 0 and 0.284 (0 to 128 px)"),
                ProjectIssue("style.cornerRadius", "must be between 0 and 0.071 (0 to 32 px)"),
                ProjectIssue("style.shadow", "must be between 0 and 1"),
                ProjectIssue("cursor.scale", "must be between 0.5 and 4"),
            ])
    }
}
