import AVFoundation
import os

/// Keeps the app running while iOS downloads from it.
///
/// iOS fetches the signed app from a server in this app, and suspends an app shortly after another one comes to the
/// front, which is exactly what happens when Safari or the Home Screen shows the install. Playing silence is the one
/// thing that prevents it for as long as an install takes. It mixes with whatever else is playing.
///
/// All of it happens on a queue of its own, because the audio system can take many seconds to answer.
final nonisolated class KeepAlive: Sendable {
    // One for all, because they share the audio session, and the first to stop must not take it from the others.
    private static let queue = DispatchQueue(label: "signer.keep-alive")
    private nonisolated(unsafe) static var count = 0
    private var queue: DispatchQueue { Self.queue }
    private let logger = Logger(subsystem: "cat.string.signer", category: "keep-alive")
    // Both are only touched on the queue.
    private nonisolated(unsafe) var player: AVAudioPlayer?
    private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []

    /// Starting takes a moment, and everybody who wanted it can be gone by then without a chance to stop it.
    deinit {
        guard player != nil else { return }
        Self.queue.async { Self.release() }
    }

    /// False when iOS refuses, which leaves the app usable but only while it stays in front.
    @discardableResult
    func start() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if observers.isEmpty {
                    // A phone call or another app can take the audio away. Take it back as soon as that is over.
                    observe(AVAudioSession.interruptionNotification)
                    observe(AVAudioSession.mediaServicesWereResetNotification)
                }
                continuation.resume(returning: player?.isPlaying == true || play())
            }
        }
    }

    func stop() {
        queue.async { [self] in
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard player != nil else { return }
            player?.stop()
            player = nil
            Self.release()
        }
    }

    private static func release() {
        count -= 1
        if count == 0 { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    private func play() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.silence, fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            if self.player == nil { Self.count += 1 }
            self.player = player
            return player.play()
        } catch {
            logger.error("cannot play silence: \(error)")
            return false
        }
    }

    private func observe(_ name: Notification.Name) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard let self, kind != AVAudioSession.InterruptionType.began.rawValue else { return }
            queue.async { if self.player != nil { _ = self.play() } }
        })
    }

    /// One second of nothing, as a WAV file.
    private static let silence: Data = {
        let rate: UInt32 = 8000, size = rate * 2
        func bytes(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var file = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8) + bytes(UInt32(16))
        // Plain samples, one channel, two bytes each.
        file += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(rate) + bytes(rate * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
        return file + Data("data".utf8) + bytes(size) + Data(count: Int(size))
    }()
}
