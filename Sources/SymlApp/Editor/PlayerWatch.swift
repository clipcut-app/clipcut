import AVFoundation

/// Tells when a player can't go on with an item, as when macOS's video service stops.
/// `failed` can run on any thread, more than once, and at once if it can't go on already.
final class PlayerWatch {
    private let statuses: [NSKeyValueObservation]
    private let ending: any NSObjectProtocol

    /// `ending` is the name of the notification an item sends when it can't be played on.
    init(_ player: AVPlayer, _ item: AVPlayerItem, ending: Notification.Name, failed: @escaping @Sendable () -> Void) {
        statuses = [
            player.observe(\.status, options: .initial) { player, _ in if player.status == .failed { failed() } },
            item.observe(\.status, options: .initial) { item, _ in if item.status == .failed { failed() } },
        ]
        self.ending = NotificationCenter.default.addObserver(forName: ending, object: item, queue: nil) { _ in
            failed()
        }
    }

    deinit { NotificationCenter.default.removeObserver(ending) }
}
