import AppKit
import Testing

@testable import ClipCutCapture

/// TEMPORARY: what a look at the open windows costs, with few and with many of them.
extension OwnWindowCaptureTests {
    @Test @MainActor func trialLooks() {
        func measure(_ label: String) {
            var costs: [Duration] = []
            for _ in 0..<40 {
                let began = ContinuousClock.now
                _ = DesktopIconWatch.openWindows()
                costs.append(ContinuousClock.now - began)
            }
            let all = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
            let middle = costs.sorted()[20]
            print("TRIAL looks \(label): \(all.count) windows, \(middle) in the middle, \(costs.max()!) most")
        }
        measure("few")
        let windows = (0..<400).map { index in
            let window = NSWindow(
                contentRect: CGRect(x: index, y: index, width: 60, height: 40), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        measure("many")
        for window in windows { window.close() }
    }
}
