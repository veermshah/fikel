import Foundation
import Observation
import SwiftData

/// Offline downloads: audio files in Application Support, metadata in SwiftData.
@MainActor
@Observable
final class DownloadManager {
    private(set) var downloadedIds: Set<String> = []
    private(set) var inProgress: Set<String> = []
    var lastError: String?

    private let api: APIClient
    private let context: ModelContext

    static let directory: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
        return url
    }()

    init(api: APIClient, context: ModelContext) {
        self.api = api
        self.context = context
        refresh()
    }

    func refresh() {
        let items = (try? context.fetch(FetchDescriptor<DownloadedTrack>())) ?? []
        downloadedIds = Set(items.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }.map(\.id))
    }

    var tracks: [Track] {
        let descriptor = FetchDescriptor<DownloadedTrack>(sortBy: [SortDescriptor(\.downloadedAt, order: .reverse)])
        return ((try? context.fetch(descriptor)) ?? []).filter { downloadedIds.contains($0.id) }.map(\.track)
    }

    func fileURL(for item: DownloadedTrack) -> URL { Self.directory.appending(path: item.fileName) }

    func localURL(for trackId: String) -> URL? {
        guard downloadedIds.contains(trackId), let item = find(trackId) else { return nil }
        return fileURL(for: item)
    }

    private func find(_ trackId: String) -> DownloadedTrack? {
        try? context.fetch(FetchDescriptor<DownloadedTrack>(predicate: #Predicate { $0.id == trackId })).first
    }

    func isDownloaded(_ track: Track) -> Bool { downloadedIds.contains(track.id) }

    func download(_ track: Track) {
        guard !downloadedIds.contains(track.id), !inProgress.contains(track.id) else { return }
        inProgress.insert(track.id)
        Task {
            defer { inProgress.remove(track.id) }
            do {
                var request = URLRequest(url: try api.downloadURL(for: track.id))
                request.timeoutInterval = 300
                let (temp, response) = try await URLSession.shared.download(for: request)
                if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
                    throw APIError.http(http.statusCode, nil)
                }
                let ext = response.suggestedFilename.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? "m4a"
                let fileName = "\(track.id).\(ext)"
                let destination = Self.directory.appending(path: fileName)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temp, to: destination)
                if let existing = find(track.id) { context.delete(existing) }
                context.insert(DownloadedTrack(track: track, fileName: fileName))
                try context.save()
                downloadedIds.insert(track.id)
            } catch {
                lastError = "Download failed: \(error.localizedDescription)"
            }
        }
    }

    func download(_ tracks: [Track]) { tracks.forEach(download) }

    func remove(_ track: Track) {
        guard let item = find(track.id) else { return }
        try? FileManager.default.removeItem(at: fileURL(for: item))
        context.delete(item)
        try? context.save()
        downloadedIds.remove(track.id)
    }

    func removeAll() {
        for item in (try? context.fetch(FetchDescriptor<DownloadedTrack>())) ?? [] {
            try? FileManager.default.removeItem(at: fileURL(for: item))
            context.delete(item)
        }
        try? context.save()
        downloadedIds = []
    }
}
