import Foundation
import Observation

enum APIError: LocalizedError {
    case invalidServerURL
    case http(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL: "Set a valid server URL in Settings."
        case let .http(code, detail): detail ?? "Server returned HTTP \(code)."
        }
    }
}

@MainActor
@Observable
final class APIClient {
    var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }

    var token: String {
        didSet { UserDefaults.standard.set(token, forKey: "apiToken") }
    }

    private let session: URLSession
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    init() {
        serverURL = UserDefaults.standard.string(forKey: "serverURL") ?? "http://localhost:8000"
        token = UserDefaults.standard.string(forKey: "apiToken") ?? ""
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        session = URLSession(configuration: configuration)
    }

    var baseURL: URL? {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: trimmed)
    }

    /// Absolute URL for an API path. The token goes in the query too, since AVPlayer media requests can't carry headers.
    func url(_ path: String, query: [URLQueryItem] = [], includeToken: Bool = false) throws -> URL {
        guard let base = baseURL, var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw APIError.invalidServerURL
        }
        var items = query
        if includeToken, !token.isEmpty { items.append(URLQueryItem(name: "token", value: token)) }
        components.queryItems = items.isEmpty ? nil : items
        // URLComponents leaves "+" alone, which servers decode as a space
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw APIError.invalidServerURL }
        return url
    }

    func prepare(_ id: String) async throws {
        let request = try request("api/prepare/\(id)", method: "POST")
        _ = try await session.data(for: request)
    }

    func streamURL(for trackId: String) throws -> URL { try url("api/stream/\(trackId)", includeToken: true) }
    func downloadURL(for trackId: String) throws -> URL { try url("api/download/\(trackId)", includeToken: true) }

    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = []) throws -> URLRequest {
        var request = URLRequest(url: try url(path, query: query))
        request.httpMethod = method
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    func send<T: Decodable>(_ request: URLRequest, as type: T.Type = T.self) async throws -> T {
        let (data, response) = try await session.data(for: request)
        try check(response, data: data)
        return try decoder.decode(T.self, from: data)
    }

    private func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200 ..< 300).contains(http.statusCode) else {
            let detail = try? decoder.decode(APIErrorBody.self, from: data).detail
            throw APIError.http(http.statusCode, detail)
        }
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await send(request(path, query: query))
    }

    func send<T: Decodable, Body: Encodable>(_ path: String, method: String, body: Body) async throws -> T {
        var request = try request(path, method: method)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        return try await send(request)
    }

    func delete(_ path: String) async throws {
        let request = try request(path, method: "DELETE")
        let (data, response) = try await session.data(for: request)
        try check(response, data: data)
    }

    func upload(_ path: String, fileURL: URL?, fields: [String: String]) async throws -> ImportJob {
        let boundary = "fikel-\(UUID().uuidString)"
        var request = try request(path, method: "POST")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (name, value) in fields {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        if let fileURL {
            let fileData = try Data(contentsOf: fileURL)
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\n")
            body.append("Content-Type: application/octet-stream\r\n\r\n")
            body.append(fileData)
            body.append("\r\n")
        }
        body.append("--\(boundary)--\r\n")
        request.httpBody = body
        return try await send(request)
    }

    // MARK: Endpoints

    func ping() async throws -> Ping { try await get("api/ping") }

    func home(exploration: Double, refresh: Bool = false) async throws -> HomeResponse {
        try await get("api/home", query: [.init(name: "exploration", value: String(exploration)), .init(name: "refresh", value: String(refresh))])
    }

    func search(_ query: String) async throws -> SearchResponse {
        try await get("api/search", query: [.init(name: "q", value: query)])
    }

    func vibeSearch(_ query: String) async throws -> VibeResponse {
        try await get("api/search/vibe", query: [.init(name: "q", value: query)])
    }

    func radio(seed: String, exploration: Double, exclude: [String], limit: Int = 20) async throws -> RadioResponse {
        try await get("api/radio/\(seed)", query: [
            .init(name: "exploration", value: String(exploration)),
            .init(name: "limit", value: String(limit)),
            .init(name: "exclude", value: exclude.suffix(150).joined(separator: ",")),
        ])
    }

    func lyrics(for trackId: String) async throws -> LyricsResponse { try await get("api/lyrics/\(trackId)") }
    func album(_ id: String) async throws -> AlbumDetail { try await get("api/browse/album/\(id)") }
    func artist(_ id: String) async throws -> ArtistDetail { try await get("api/browse/artist/\(id)") }
    func artist(for trackId: String) async throws -> ArtistSummary { try await get("api/tracks/\(trackId)/artist") }
    func remotePlaylist(_ id: String) async throws -> RemotePlaylistDetail { try await get("api/browse/playlist/\(id)") }

    func library() async throws -> [Track] {
        var tracks: [Track] = []
        while true {
            let page: TrackList = try await get("api/library", query: [
                URLQueryItem(name: "offset", value: String(tracks.count)),
                URLQueryItem(name: "limit", value: "500")
            ])
            tracks.append(contentsOf: page.tracks)
            if page.tracks.count < 500 { return tracks }
        }
    }

    func setLiked(_ track: Track, liked: Bool) async throws {
        if liked {
            let _: [String: AnyCodable] = try await send("api/library/\(track.id)", method: "PUT", body: track.meta)
        } else {
            try await delete("api/library/\(track.id)")
        }
    }

    func sendEvents(_ events: [EventPayload]) async throws {
        let _: [String: AnyCodable] = try await send("api/events", method: "POST", body: EventBatch(events: events))
    }

    func playlists() async throws -> [PlaylistSummary] { (try await get("api/playlists") as PlaylistList).playlists }
    func playlist(_ id: Int) async throws -> PlaylistDetail { try await get("api/playlists/\(id)") }

    func createPlaylist(name: String, trackIds: [String] = []) async throws -> PlaylistDetail {
        try await send("api/playlists", method: "POST", body: ["name": AnyCodable(name), "track_ids": AnyCodable(trackIds)])
    }

    func addToPlaylist(_ id: Int, trackIds: [String]) async throws -> PlaylistDetail {
        try await send("api/playlists/\(id)/tracks", method: "POST", body: ["track_ids": trackIds])
    }

    func removeFromPlaylist(_ id: Int, trackId: String, index: Int) async throws -> PlaylistDetail {
        try await send(request("api/playlists/\(id)/tracks/\(trackId)", method: "DELETE", query: [.init(name: "index", value: String(index))]))
    }

    func renamePlaylist(_ id: Int, name: String) async throws -> PlaylistDetail {
        try await send("api/playlists/\(id)", method: "PATCH", body: ["name": name])
    }

    func deletePlaylist(_ id: Int) async throws { try await delete("api/playlists/\(id)") }

    func importTakeout(fileURL: URL) async throws -> ImportJob { try await upload("api/import/youtube", fileURL: fileURL, fields: [:]) }
    func importPlaylist(url: String) async throws -> ImportJob { try await upload("api/import/youtube", fileURL: nil, fields: ["url": url]) }
    func importJob(_ id: String) async throws -> ImportJob { try await get("api/import/\(id)") }
}

/// Minimal type-erased JSON value for loosely-typed request/response bodies.
struct AnyCodable: Codable, Sendable {
    let value: any Sendable

    init(_ value: any Sendable) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { value = Optional<String>.none as any Sendable }
        else if let bool = try? container.decode(Bool.self) { value = bool }
        else if let number = try? container.decode(Double.self) { value = number }
        else if let string = try? container.decode(String.self) { value = string }
        else if let array = try? container.decode([AnyCodable].self) { value = array }
        else { value = try container.decode([String: AnyCodable].self) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case let bool as Bool: try container.encode(bool)
        case let int as Int: try container.encode(int)
        case let double as Double: try container.encode(double)
        case let string as String: try container.encode(string)
        case let strings as [String]: try container.encode(strings)
        case let array as [AnyCodable]: try container.encode(array)
        case let object as [String: AnyCodable]: try container.encode(object)
        default: try container.encodeNil()
        }
    }
}

private extension Data {
    mutating func append(_ string: String) { append(Data(string.utf8)) }
}
