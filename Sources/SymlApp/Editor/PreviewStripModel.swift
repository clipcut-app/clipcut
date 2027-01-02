import Foundation
import Observation

/// Whether the strip over the full-screen preview shows. It comes when the pointer moves or a
/// key is pressed and goes a while after, but never while something holds it.
@MainActor @Observable
final class PreviewStripModel {
    static let lingers = Duration.seconds(2)

    /// What keeps it there.
    enum Hold {
        case pointer, focus, scrubbing, voiceOver
    }

    private(set) var isShown = false
    /// Called as it goes, to hide the pointer with it.
    @ObservationIgnored var onHide: () -> Void = {}
    @ObservationIgnored private var holds: Set<Hold> = []
    @ObservationIgnored private var leaving: Task<Void, Never>?
    private let wait: @MainActor (Duration) async -> Void

    /// Tests pass their own `wait`.
    init(wait: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.wait = wait
    }

    /// The pointer moved or a key was pressed.
    func stirred() {
        if !isShown { isShown = true }
        leaving?.cancel()
        leaving = nil
        guard holds.isEmpty else { return }
        leaving = Task { [weak self, wait] in
            await wait(Self.lingers)
            guard !Task.isCancelled, let self else { return }
            isShown = false
            onHide()
        }
    }

    func hold(_ hold: Hold, _ isHeld: Bool) {
        guard holds.contains(hold) != isHeld else { return }
        if isHeld { holds.insert(hold) } else { holds.remove(hold) }
        stirred()
    }

    /// Going back to the editor: it goes at once.
    func end() {
        leaving?.cancel()
        leaving = nil
        holds = []
        isShown = false
    }

    /// How far it is from the bottom of the display: in the middle of the gap under the picture
    /// where that has room for it, else this much and over the picture.
    static func bottomMargin(under picture: CGRect, in view: CGSize) -> Double {
        let gap = view.height - picture.maxY - height
        return gap >= Self.least ? min((gap / 2).rounded(), most) : most
    }

    static let size = CGSize(width: 760, height: height)
    private static let height = 52.0
    private static let least = 8.0
    private static let most = 24.0
}

/// F: the full-screen preview, or back to the editor. By what the key types, and by its place
/// on a US keyboard on layouts without Latin letters, as for the timeline's I, O and C.
enum FullScreenPreviewKey {
    static func isPressed(keyCode: UInt16, characters: String?) -> Bool {
        characters?.lowercased() == "f" || keyCode == 3 && TimelineKey.standsInForKey(characters)
    }
}
