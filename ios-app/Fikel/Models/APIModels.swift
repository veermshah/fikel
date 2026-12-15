import Foundation

struct Track: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var artist: String
    var album: String?
    var duration: Double?
    var artworkUrl: String?
    var coverUrl: String?
    var liked: Bool?
    var cached: Bool?
    var score: Double?
    var similarity: Double?

    var artworkURL: URL? { (artworkUrl ?? coverUrl).flatMap(URL.init(string:)) }

    var meta: TrackMeta {
        TrackMeta(id: id, title: title, artist: artist, album: album, duration: duration, thumbnail: artworkUrl)
    }
}

struct TrackMeta: Codable, Sendable {
    let id: String
    var title: String?
    var artist: String?
    var album: String?
    var duration: Double?
    var thumbnail: String?
}

struct Mix: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var subtitle: String?
    var tracks: [Track]
}

struct HomeResponse: Codable {
    var exploration: Double
    var needsImport: Bool
    var mixes: [Mix]
    var topArtists: [String]?
}

struct AlbumSummary: Codable, Identifiable, Hashable {
    var id: String?
    var title: String?
    var artist: String?
    var year: String?
    var thumbnail: String?
}

struct ArtistSummary: Codable, Identifiable, Hashable {
    var id: String?
    var name: String?
    var thumbnail: String?
}

struct RemotePlaylist: Codable, Identifiable, Hashable {
    var id: String?
    var title: String?
    var author: String?
    var thumbnail: String?
}

struct SearchResponse: Codable {
    var songs: [Track]
    var albums: [AlbumSummary]
    var artists: [ArtistSummary]
    var playlists: [RemotePlaylist]
}

struct VibeResponse: Codable {
    var mode: String
    var query: String
    var tracks: [Track]
}

struct RadioResponse: Codable {
    var seed: Track
    var tracks: [Track]
}

struct TrackList: Codable {
    var tracks: [Track]
}

struct AlbumDetail: Codable {
    var id: String
    var title: String?
    var artist: String?
    var year: String?
    var thumbnail: String?
    var tracks: [Track]
}

struct ArtistDetail: Codable {
    var id: String
    var name: String?
    var thumbnail: String?
    var description: String?
    var subscribers: String?
    var songsPlaylistId: String?
    var songs: [Track]
    var albums: [AlbumSummary]
    var singles: [AlbumSummary]?
    var related: [ArtistSummary]?
}

struct RemotePlaylistDetail: Codable {
    var id: String
    var title: String?
    var tracks: [Track]
}

struct LyricLine: Codable, Hashable {
    var time: Double
    var text: String
}

struct LyricsResponse: Codable {
    var trackId: String
    var found: Bool
    var synced: Bool
    var instrumental: Bool
    var lines: [LyricLine]
    var plain: String?
}

struct PlaylistSummary: Codable, Identifiable, Hashable {
    let id: Int
    var name: String
    var description: String
    var trackCount: Int
    var artworkUrl: String?
}

struct PlaylistList: Codable {
    var playlists: [PlaylistSummary]
}

struct PlaylistDetail: Codable, Identifiable {
    let id: Int
    var name: String
    var description: String
    var trackCount: Int
    var tracks: [Track]
}

struct ImportJob: Codable, Identifiable {
    let id: String
    var kind: String
    var status: String
    var message: String?
    var total: Int
    var processed: Int

    var finished: Bool { status == "done" || status == "failed" }
}

struct Ping: Codable {
    struct Clap: Codable {
        var enabled: Bool
        var available: Bool
        var loaded: Bool
        var device: String?
    }

    var status: String
    var version: String
    var authRequired: Bool
    var clap: Clap
    var indexedTracks: Int
    var analysisQueue: Int
}

struct EventPayload: Codable, Sendable {
    var trackId: String
    var type: String
    var position: Double?
    var duration: Double?
    var timestamp: Date
    var track: TrackMeta?
}

struct EventBatch: Codable, Sendable {
    var events: [EventPayload]
}

struct APIErrorBody: Codable {
    var detail: String?
}
