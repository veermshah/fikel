import Foundation
import SwiftData

@Model
final class DownloadedTrack {
    @Attribute(.unique) var id: String
    var title: String
    var artist: String
    var album: String?
    var duration: Double?
    var artworkUrl: String?
    var fileName: String
    var downloadedAt: Date

    init(track: Track, fileName: String) {
        id = track.id
        title = track.title
        artist = track.artist
        album = track.album
        duration = track.duration
        artworkUrl = track.artworkUrl
        self.fileName = fileName
        downloadedAt = .now
    }

    var track: Track {
        Track(id: id, title: title, artist: artist, album: album, duration: duration, artworkUrl: artworkUrl, cached: true)
    }
}

/// Telemetry recorded while the server was unreachable; flushed on the next successful connection.
@Model
final class PendingEvent {
    var trackId: String
    var type: String
    var position: Double?
    var duration: Double?
    var timestamp: Date
    var trackData: Data?

    init(_ payload: EventPayload) {
        trackId = payload.trackId
        type = payload.type
        position = payload.position
        duration = payload.duration
        timestamp = payload.timestamp
        trackData = payload.track.flatMap { try? JSONEncoder().encode($0) }
    }

    var payload: EventPayload {
        EventPayload(trackId: trackId, type: type, position: position, duration: duration, timestamp: timestamp,
                     track: trackData.flatMap { try? JSONDecoder().decode(TrackMeta.self, from: $0) })
    }
}
