import Foundation

/// Opens the input as a `project.json`. A file that opens must be valid, and must be the
/// same project once it is written and opened again.
@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzProject(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
    let data = Data(UnsafeBufferPointer(start: bytes, count: count))
    guard let project = try? ProjectFile.decode(data) else { return 0 }
    precondition(project.validate().isEmpty, "a project that opened is not valid")
    do {
        let again = try ProjectFile.decode(ProjectFile.encode(project))
        precondition(again == project, "a project changed when it was saved")
    } catch {
        fatalError("a project that opened does not open once it is saved: \(error)")
    }
    // What the preview and export read first.
    let map = project.timeline.makeMap()
    precondition(map.outputDuration > .zero && map.outputDuration <= project.timeline.sourceDuration)
    return 0
}
