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
        case held(Int32)
        case freed
    }

    private let state = Mutex(State.empty)

    deinit { free() }

    /// Takes the space, unless it has been freed already. A disk that has no room for it
    /// holds none back, which leaves the recording as it would be without this.
    func fill(in folder: PackageFolder) {
        state.withLock { state in
            guard case .empty = state, let descriptor = folder.makeUnnamedFile() else { return }
            // Ones, because a disk can store zeros without giving them room.
            // Written out at once: until then the disk may not have given it any.
            let ones = Data(repeating: 0xFF, count: Self.size)
            if PackageFolder.writeAll(ones, to: descriptor) == nil, fsync(descriptor) == 0 {
                state = .held(descriptor)
            } else {
                close(descriptor)
            }
        }
    }

    /// Gives the space back. None is taken after this.
    func free() {
        state.withLock { state in
            if case .held(let descriptor) = state { close(descriptor) }
            state = .freed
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
