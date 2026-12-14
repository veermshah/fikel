import ActivityKit
import Foundation

struct PlaybackAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let title: String
        let artist: String
        let next: String?
        let started: Date
        let duration: Double
        let elapsed: Double
        let playing: Bool
        let buffering: Bool

        var end: Date { started.addingTimeInterval(max(1, duration)) }
        var symbol: String { buffering ? "hourglass" : playing ? "waveform" : "pause.fill" }
    }
}
