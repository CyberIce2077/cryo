import AVFoundation

/// Plays recordings inside Cryo, one at a time (only the audio of a dropped-in video). Posts `Player.changed` on main
/// when playback starts, pauses, switches or stops, and every half second while playing, so the popup's play buttons
/// and the Meetings window follow along.
final class Player {
    static let shared = Player()
    static let changed = Notification.Name("PlayerChanged")
    private(set) var playing: URL?
    private let player = AVPlayer()
    private var watch: DispatchSourceFileSystemObject?

    var isPlaying: Bool { player.rate != 0 }
    var elapsed: TimeInterval { Player.seconds(player.currentTime()) }
    var duration: TimeInterval { Player.seconds(player.currentItem?.duration ?? .zero) }

    private init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 2), queue: .main) { [weak self] _ in self?.post() }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] n in
            if let self, n.object as? AVPlayerItem === player.currentItem { stop() } // at the end: stopped, back to the start
        }
    }

    /// Plays `url`, or pauses it if it's playing. Another recording stops the current one.
    func toggle(_ url: URL) {
        if url != playing {
            stop()
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { return }
            playing = url
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.delete, .rename], queue: .main)
            watch?.setEventHandler { [weak self] in self?.stop() } // deleted or moved, e.g. to the Trash
            watch?.setCancelHandler { close(fd) }
            watch?.resume()
        }
        isPlaying ? player.pause() : player.play()
        post()
    }

    func stop() {
        watch?.cancel()
        watch = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = nil
        post()
    }

    private static func seconds(_ t: CMTime) -> TimeInterval { t.seconds.isFinite ? t.seconds : 0 }
    private func post() { NotificationCenter.default.post(name: Player.changed, object: nil) }
}
