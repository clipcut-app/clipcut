import Foundation
import Synchronization

/// Space on the disk that a recording holds on to while it runs and lets go of when it ends,
/// so that its project can still be written once the disk is full. Without a project the
/// editor can't open the movie.
///
/// It is a file without a name: removed as soon as it is made, and gone once it is closed,
/// also when ClipCut quits or crashes. So nothing is ever left in the package.
final class ReservedSpace: Sendable {
    /// A project without edits is a few kilobytes. A disk also needs room for its own records
    /// of a new file: 256 KB was not always enough for that on APFS.
    static let size = 1 << 20

    private enum State {
        case empty
        case made(Int32)
        /// `fill()` has the file and closes it, unless it can leave it held.
        case filling
        case held(Int32)
        case freed
    }

    private let state = Mutex(State.empty)
    /// Called when the file is written and not yet on the disk, so a test can be a slow disk.
    private let whenWritten: (@Sendable (Int32) -> Void)?

    init(whenWritten: (@Sendable (Int32) -> Void)? = nil) {
        self.whenWritten = whenWritten
    }

    deinit { free() }

    /// Makes the file, still empty. For the moment this takes the file has a name, and the
    /// package could not be removed.
    func make(in folder: PackageFolder) {
        state.withLock { state in
            guard case .empty = state, let descriptor = folder.makeUnnamedFile() else { return }
            state = .made(descriptor)
        }
    }

    /// Takes the space, unless it has been freed already. It takes as long as the disk does.
    /// A disk that has no room for it holds none back, which leaves the recording as it would
    /// be without this.
    func fill() {
        let made = state.withLock { state -> Int32? in
            guard case .made(let descriptor) = state else { return nil }
            state = .filling
            return descriptor
        }
        guard let descriptor = made else { return }
        // Ones, because a disk can store zeros without giving them room.
        // Written out at once: until then the disk may not have given it any.
        // Outside the lock, so that `free()` never waits for the disk.
        var isFilled = PackageFolder.writeAll(Data(repeating: 0xFF, count: Self.size), to: descriptor) == nil
        whenWritten?(descriptor)
        isFilled = isFilled && fsync(descriptor) == 0
        let isHeld = state.withLock { state in
            guard isFilled, case .filling = state else { return false }
            state = .held(descriptor)
            return true
        }
        if !isHeld { close(descriptor) }
    }

    /// Gives the space back, or has `fill()` do so once the disk lets it. None is taken after this.
    func free() {
        let last = state.withLock { state in
            defer { state = .freed }
            return state
        }
        switch last {
        case .made(let descriptor), .held(let descriptor): close(descriptor)
        case .empty, .filling, .freed: break
        }
    }

    /// How much of the disk is held, in bytes.
    var held: Int {
        state.withLock { state in
            var info = stat()
            guard case .held(let descriptor) = state, fstat(descriptor, &info) == 0 else { return 0 }
            return Int(info.st_blocks) * 512
        }
    }
}
