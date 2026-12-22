import Foundation

/// Reads the input as an `events.jsonl`. Events that are read must be valid and in time
/// order, and must be the same once they are written and read again.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzEvents(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
    let data = Data(UnsafeBufferPointer(start: bytes, count: count))
    guard let events = try? InputEventLog.decode(data) else { return 0 }
    precondition(events.allSatisfy(\.isValid), "an event that was read is not valid")
    precondition(zip(events, events.dropFirst()).allSatisfy { $0.time <= $1.time }, "events are out of order")
    do {
        let again = try InputEventLog.decode(InputEventLog.encode(events))
        precondition(again == events, "events changed when they were written")
    } catch {
        fatalError("events that were read are not read once they are written: \(error)")
    }
    // What a recording's project is made from.
    let recording = Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080)
    let project = Project(recording: recording, duration: ProjectLimits.maxDuration)
    _ = ZoomPlanner.regions(for: events, in: project)
    return 0
}
