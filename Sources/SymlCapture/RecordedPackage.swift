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
        var isUnwanted = false
    }

    private let state = Mutex(State())

    public init() {}

    func hold(_ folder: PackageFolder) {
        state.withLock { $0.folder = folder }
    }

    /// Where the package is now, also after it was renamed. `nil` before it is made, and once
    /// it is gone.
    public var currentURL: URL? { state.withLock { $0.folder }?.currentURL }

    /// Says that the recording will be removed once it has ended, so ending it should not
    /// wait for an encoder that is too busy for its first or last frame.
    public func willBeRemoved() {
        state.withLock { $0.isUnwanted = true }
    }

    var isUnwanted: Bool { state.withLock { $0.isUnwanted } }

    /// The movie writer stopped answering, and may still open its movie or write to it.
    func leaveToItsWriter() {
        state.withLock { $0.writerIsStuck = true }
    }

    /// Removes the recording. Call it once `Recorder.record` has returned or thrown.
    ///
    /// Returns where the recording is if it is still there. It is left whole when its package
    /// was moved while it was being recorded, when the movie cannot be removed, or when the
    /// package holds something that is not the recording's. Returns `nil` when the recording
    /// is gone, which includes one that never made a package.
    ///
    /// If the movie writer stopped answering, the recording's files are removed and its empty
    /// folders stay, because the writer opens its movie by path and may still go on.
    public func remove() -> URL? {
        let (folder, writerIsStuck) = state.withLock { ($0.folder, $0.writerIsStuck) }
        guard let folder else { return nil }
        guard writerIsStuck else { return folder.removeRecording() }
        return folder.isAtItsPath && folder.removeFiles() ? nil : folder.currentURL
    }
}
