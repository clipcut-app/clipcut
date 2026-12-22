import Testing

@testable import ClipCutCapture

/// TEMPORARY: what a look at the open windows costs.
extension OwnWindowCaptureTests {
    @Test func trialLooks() {
        let windows = DesktopIconWindows()
        var costs: [Duration] = []
        for _ in 0..<40 {
            let began = ContinuousClock.now
            _ = windows.now()
            costs.append(ContinuousClock.now - began)
        }
        let all = DesktopIconWindows.allNumbers()
        print("TRIAL looks: \(all.count) windows, first \(costs[0]), second \(costs[1])")
        print("TRIAL looks: later ones \(costs.dropFirst(2).sorted()[19]) in the middle, icons \(windows.now().count)")
    }
}
