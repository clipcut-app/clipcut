import AppKit
import ScreenCaptureKit
// Films the subject's window in several ways, and says what each holds.
func bounds(_ id: CGWindowID) -> CGRect {
    let one = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first
    return CGRect(dictionaryRepresentation: one!["kCGWindowBounds"] as! CFDictionary)!
}


// Does a new filter for the window say how far its attached windows reach?
@main struct Reach {
    static func main() async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        await MainActor.run { _ = NSApplication.shared }
        let subject = Process(); subject.executableURL = URL(filePath: CommandLine.arguments[1])
        let (input, out) = (Pipe(), Pipe()); subject.standardInput = input; subject.standardOutput = out
        try subject.run()
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        let id = CGWindowID(line.split(whereSeparator: { " \n".contains($0) })[1])!
        func say(_ s: String) { input.fileHandleForWriting.write(Data((s + "\n").utf8)) }
        try await Task.sleep(for: .seconds(2))
        let first = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows.first { $0.windowID == id }!
        let old = SCContentFilter(desktopIndependentWindow: first)
        for kind in ["nothing", "sheet", "child", "left", "wide", "second", "palette", "popover", "lowmenu", "move"] {
            if kind != "nothing" { say(kind) }
            try await Task.sleep(for: .seconds(1))
            let start = ContinuousClock.now
            let window = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows.first { $0.windowID == id }!
            let listed = ContinuousClock.now
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let info = SCShareableContent.info(for: filter)
            let done = ContinuousClock.now
            let same = SCContentFilter(desktopIndependentWindow: first)
            print("REACH \(kind): window \(bounds(id)) new filter \(filter.contentRect) info \(info.contentRect) old filter \(old.contentRect) info \(SCShareableContent.info(for: old).contentRect) first window again \(same.contentRect); list \(listed - start) rest \(done - listed)")
            let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).filter { ($0["kCGWindowOwnerPID"] as? Int32) == subject.processIdentifier }
            for w in list { print("    \(w.filter { !["kCGWindowOwnerName", "kCGWindowStoreType", "kCGWindowMemoryUsage", "kCGWindowSharingState"].contains($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key.dropFirst(9)) \("\($0.value)".split(whereSeparator: { " \n".contains($0) }).joined())" }.joined(separator: ", "))") }
            if kind == "lowmenu" { try await Task.sleep(for: .seconds(4)) } else if kind != "nothing" { say(kind + "-off") }
            try await Task.sleep(for: .seconds(1))
        }
        subject.terminate()
    }
}
