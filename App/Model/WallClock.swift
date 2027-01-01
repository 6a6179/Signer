import Foundation
import Observation

/// The time that the screens go by. It moves on by itself, because nothing else makes them look again when another day
/// begins or something has just expired.
@Observable
final class WallClock {
    static var now: Date { shared.time }

    private static let shared = WallClock()
    private var time = Date.now

    private init() {
        // After hours in the background, this goes on right away.
        Task { while await (try? Task.sleep(for: .seconds(60))) != nil { time = .now } }
    }
}
