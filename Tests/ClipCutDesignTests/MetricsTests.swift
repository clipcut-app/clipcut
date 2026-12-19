import Testing

@testable import ClipCutDesign

@Suite struct MetricsTests {
    @Test func clampSpringIsCriticallyDamped() {
        // Critical damping for unit mass is 2 * sqrt(stiffness); at or above it there is no overshoot.
        let (stiffness, damping) = Motion.clampSpring
        #expect(damping >= 2 * stiffness.squareRoot())
    }

    @Test func clampCurveNeverOvershoots() {
        let curve = Motion.clampCurve
        for value in [curve.x1, curve.y1, curve.x2, curve.y2] {
            #expect((0...1).contains(value))
        }
    }

    @Test func toolbarTextIsAtLeastElevenPoints() {
        // The toolbar spec's minimum size for words and numbers. Edge labels are the one
        // exception: Martian Mono capitals are 0.8 em tall, so 10 pt capitals stand 8 pt high,
        // taller than an 11 pt sans capital. Keep them at 10 pt; never use them for sentences.
        for style in [
            Typography.toolbar, Typography.tag, Typography.mono, Typography.timecode, Typography.timecodeLarge,
        ] {
            #expect(style.size >= 11)
        }
        #expect(Typography.edge.size == 10 && Typography.edge.uppercase)
    }

    @Test func motionStaysShort() {
        for duration in [Motion.clamp, Motion.fold, Motion.fade, Motion.hide] {
            #expect(duration > 0 && duration <= 0.2)
        }
    }

    @Test func shadowRadiusIsHalfTheCSSBlur() {
        #expect(Elevation.float.radius == 20)
    }
}
