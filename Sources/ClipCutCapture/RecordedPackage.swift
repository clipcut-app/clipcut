import Foundation
import Synchronization

/// The package one recording makes, held by its folders from the moment they are made, so
/// that the recording can still be thrown away after it has ended.
///
/// By then the package's path can lead somewhere else: the package can have been renamed,
/// and another one put in its place. Only the folders the recording made are ever touched.
public final class RecordedPackage: Sendable {
    private struct State {
        var folder: PackageFolder?
        var writerIsStuck = false
    }

    private let state = Mutex(State())

    public init() {}

    func hold(_ folder: PackageFolder) {
        state.withLock { $0.folder = folder }
    }

    /// The movie writer stopped answering, and may still open its movie or write to it.
    func leaveToItsWriter() {
        state.withLock { $0.writerIsStuck = true }
    }

    /// Removes the recording. Call it once `Recorder.record` has returned or thrown.
    ///
    /// Returns where the package is if it is still there. It is left whole when it was moved
    /// while it was being recorded, when the movie cannot be removed, or when it holds
    /// something that is not the recording's. If its movie writer stopped answering, its
    /// files are removed and its folders stay, because the writer opens its movie by path
    /// and may still go on. Returns `nil` when nothing is left, which includes a recording
    /// that never made a package.
    public func remove() -> URL? {
        let (folder, writerIsStuck) = state.withLock { ($0.folder, $0.writerIsStuck) }
        guard let folder else { return nil }
        guard writerIsStuck else { return folder.removeRecording() }
        if folder.isAtItsPath { folder.removeFiles() }
        return folder.currentURL
    }
}
