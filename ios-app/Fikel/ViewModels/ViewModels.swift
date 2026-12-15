import Foundation
import Observation

enum ExplorationLevel: Double, CaseIterable, Identifiable {
    case comfort = 0.0
    case discovery = 0.35
    case deepCuts = 0.7

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .comfort: "Comfort"
        case .discovery: "Discover"
        case .deepCuts: "Deep cuts"
        }
    }

    static func nearest(_ value: Double) -> ExplorationLevel {
        allCases.min { abs($0.rawValue - value) < abs($1.rawValue - value) } ?? .discovery
    }
}

@MainActor
@Observable
final class HomeViewModel {
    var home: HomeResponse?
    var isLoading = false
    var error: String?

    func load(api: APIClient, exploration: Double, refresh: Bool = false) async {
        isLoading = true
        defer { isLoading = false }
        do {
            home = try await api.home(exploration: exploration, refresh: refresh)
            error = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
@Observable
final class SearchViewModel {
    enum Mode: String, CaseIterable, Identifiable {
        case standard = "Standard"
        case vibe = "Vibe"
        case downloads = "Downloads"
        var id: String { rawValue }
    }

    var query = ""
    var mode: Mode = .standard
    var results: SearchResponse?
    var vibe: VibeResponse?
    var isLoading = false
    var error: String?
    private var task: Task<Void, Never>?

    func search(api: APIClient, debounce: Bool = true) {
        task?.cancel()
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, mode != .downloads else {
            isLoading = false
            error = nil
            results = nil
            vibe = nil
            return
        }
        let mode = mode
        task = Task {
            if debounce { try? await Task.sleep(for: .milliseconds(mode == .vibe ? 600 : 350)) }
            guard !Task.isCancelled else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                switch mode {
                case .downloads: return
                case .standard: results = try await api.search(query)
                case .vibe: vibe = try await api.vibeSearch(query)
                }
                error = nil
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

@MainActor
@Observable
final class ImportViewModel {
    var playlistURL = ""
    var job: ImportJob?
    var isUploading = false
    var error: String?

    func importFile(_ url: URL, api: APIClient) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        await run { try await api.importTakeout(fileURL: url) }
        await poll(api: api)
    }

    func importPlaylist(api: APIClient) async {
        let url = playlistURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        await run { try await api.importPlaylist(url: url) }
        await poll(api: api)
    }

    private func run(_ operation: () async throws -> ImportJob) async {
        isUploading = true
        error = nil
        defer { isUploading = false }
        do {
            job = try await operation()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func poll(api: APIClient) async {
        while let current = job, !current.finished, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            if let updated = try? await api.importJob(current.id) { job = updated }
        }
    }
}
