import AVFoundation
import Observation
import SwiftData

@MainActor
@Observable
final class DownloadManager {
    func matching(_ filter: String) -> [Track] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return tracks }
        return tracks.filter { track in
            [track.title, track.artist, track.album ?? ""].contains { $0.localizedStandardContains(query) }
        }
    }

    private struct Snapshot: Codable {
        let pending: [Track]
        let failures: [Failure]
    }

    struct Failure: Identifiable, Codable {
        let track: Track
        let message: String
        var id: String { track.id }
    }

    private(set) var downloadedIds: Set<String> = []
    private(set) var tracks: [Track] = []
    private(set) var bytesUsed: Int64 = 0
    private(set) var queue: [Track] = []
    private(set) var failures: [Failure] = []
    var lastError: String?

    private let api: APIClient
    private let context: ModelContext
    private let directory: URL
    private let session: URLSession
    private var active: Task<Void, Never>?
    private var queueFile: URL { directory.appending(path: "queue.json") }
    private var lyricsDirectory: URL { directory.appending(path: "lyrics", directoryHint: .isDirectory) }
    private func lyricsFile(_ trackId: String) -> URL { lyricsDirectory.appending(path: "\(trackId).json") }

    init(api: APIClient, context: ModelContext,
         directory: URL = URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory),
         session: URLSession = .shared) {
        self.api = api
        self.context = ModelContext(context.container)
        self.directory = directory
        self.session = session
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try folder.setResourceValues(values)
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
        guard FileManager.default.fileExists(atPath: queueFile.path) else { return }
        do {
            let data = try Data(contentsOf: queueFile)
            let decoder = JSONDecoder()
            if let snapshot = try? decoder.decode(Snapshot.self, from: data) {
                failures = snapshot.failures
                download(snapshot.pending)
            } else {
                download(try decoder.decode([Track].self, from: data))
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func refresh() {
        let descriptor = FetchDescriptor<DownloadedTrack>(sortBy: [SortDescriptor(\.downloadedAt, order: .reverse)])
        do {
            var bytes: Int64 = 0
            let saved = try context.fetch(descriptor).compactMap { item -> Track? in
                let url = directory.appending(path: item.fileName)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return nil }
                bytes += Int64(size)
                return item.track
            }
            tracks = saved
            downloadedIds = Set(saved.map(\.id))
            bytesUsed = bytes
        } catch {
            lastError = error.localizedDescription
        }
    }

    func localURL(for trackId: String) -> URL? {
        guard downloadedIds.contains(trackId), let item = try? find(trackId) else { return nil }
        let url = directory.appending(path: item.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            refresh()
            return nil
        }
        return url
    }

    private func find(_ trackId: String) throws -> DownloadedTrack? {
        try context.fetch(FetchDescriptor<DownloadedTrack>(predicate: #Predicate { $0.id == trackId })).first
    }

    func isDownloaded(_ track: Track) -> Bool { downloadedIds.contains(track.id) }
    func isQueued(_ track: Track) -> Bool { queue.contains { $0.id == track.id } }
    func download(_ track: Track) { download([track]) }

    func download(_ tracks: [Track]) {
        var known = downloadedIds.union(queue.map(\.id))
        let additions = tracks.filter { known.insert($0.id).inserted }
        failures.removeAll { known.contains($0.id) }
        queue.append(contentsOf: additions)
        updateQueue()
    }

    func cancel(_ track: Track) {
        if queue.first?.id == track.id { active?.cancel() }
        queue.removeAll { $0.id == track.id }
        failures.removeAll { $0.id == track.id }
        updateQueue()
    }

    func cancelAll() {
        active?.cancel()
        queue.removeAll()
        updateQueue()
    }

    // Keep the active track at the front so interrupted transfers restart on launch.
    private func updateQueue() {
        do {
            let snapshot = Snapshot(pending: queue, failures: failures)
            try JSONEncoder().encode(snapshot).write(to: queueFile, options: .atomic)
        } catch {
            lastError = error.localizedDescription
        }
        guard active == nil, let track = queue.first else { return }
        active = Task {
            do {
                try Task.checkCancellation()
                try await saveAudio(track)
            } catch {
                if !Task.isCancelled {
                    failures.append(Failure(track: track, message: error.localizedDescription))
                }
            }
            if !Task.isCancelled { queue.removeFirst() }
            active = nil
            updateQueue()
        }
    }

    private func saveAudio(_ track: Track) async throws {
        var request = URLRequest(url: try api.downloadURL(for: track.id))
        request.timeoutInterval = 300
        let (temp, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw APIError.http(http.statusCode, nil)
        }
        let destination = directory.appending(path: UUID().uuidString + ".m4a")
        try FileManager.default.moveItem(at: temp, to: destination)
        do {
            let asset = AVURLAsset(url: destination)
            guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
                throw URLError(.cannotDecodeContentData)
            }
            try Task.checkCancellation()
            let previous = try find(track.id)
            let oldName = previous?.fileName
            if let previous { context.delete(previous) }
            context.insert(DownloadedTrack(track: track, fileName: destination.lastPathComponent))
            try context.save()
            if let oldName { try? FileManager.default.removeItem(at: directory.appending(path: oldName)) }
            downloadedIds.insert(track.id)
            tracks.insert(track, at: 0)
            bytesUsed += Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            Task { [weak self, api, id = track.id] in
                if let lyrics = try? await api.lyrics(for: id) {
                    self?.storeLyrics(lyrics, for: id)
                }
            }
        } catch {
            context.rollback()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func savedLyrics(for trackId: String) -> LyricsResponse? {
        guard let data = try? Data(contentsOf: lyricsFile(trackId)) else { return nil }
        return try? JSONDecoder().decode(LyricsResponse.self, from: data)
    }

    /// Keeps lyrics beside a downloaded song so they show offline.
    func storeLyrics(_ lyrics: LyricsResponse, for trackId: String) {
        guard downloadedIds.contains(trackId), lyrics.found || lyrics.instrumental,
              let data = try? JSONEncoder().encode(lyrics) else { return }
        try? FileManager.default.createDirectory(at: lyricsDirectory, withIntermediateDirectories: true)
        try? data.write(to: lyricsFile(trackId), options: .atomic)
    }

    func remove(_ track: Track) { remove(ids: [track.id]) }

    func removeAll() {
        failures.removeAll()
        cancelAll()
        remove(ids: downloadedIds)
    }

    private func remove(ids: Set<String>) {
        defer { refresh() }
        do {
            for item in try context.fetch(FetchDescriptor<DownloadedTrack>()) where ids.contains(item.id) {
                let url = directory.appending(path: item.fileName)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try? FileManager.default.removeItem(at: lyricsFile(item.id))
                context.delete(item)
            }
            try context.save()
        } catch {
            context.rollback()
            lastError = error.localizedDescription
        }
    }
}
