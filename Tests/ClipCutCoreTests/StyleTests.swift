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
}
