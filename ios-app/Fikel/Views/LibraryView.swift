import SwiftUI

struct LibraryView: View {
    enum Section: String, CaseIterable, Identifiable {
        case liked = "Liked"
        case playlists = "Playlists"
        case downloads = "Downloads"
        var id: String { rawValue }
    }

    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var section: Section = .liked
    @State private var liked: [Track] = []
    @State private var playlists: [PlaylistSummary] = []
    @State private var error: String?
    @State private var creating = false
    @State private var newName = ""
    @State private var filter = ""

    private var visibleLikes: [Track] {
        var seen = Set<String>()
        return (player.recentLikes + liked + downloads.tracks).filter {
            player.isLiked($0) && seen.insert($0.id).inserted
        }
    }

    private var filteredDownloads: [Track] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return downloads.tracks }
        return downloads.tracks.filter { track in
            [track.title, track.artist, track.album ?? ""].contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        List {
            Picker("Section", selection: $section) {
                ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if section != .downloads, !downloads.failures.isEmpty || !downloads.queue.isEmpty {
                Button { section = .downloads } label: {
                    if !downloads.failures.isEmpty {
                        Label("Review failed downloads (\(downloads.failures.count))", systemImage: "exclamationmark.circle")
                    } else {
                        Label("Downloading · \(downloads.queue.count) left", systemImage: "arrow.down.circle")
                    }
                }
            }
            if let error, section != .downloads {
                ErrorBanner(message: error) { Task { await load() } }
            }
            switch section {
            case .liked: trackSection(visibleLikes, empty: "Songs you like show up here.")
            case .downloads:
                DownloadActivity()
                if !downloads.tracks.isEmpty {
                    HStack {
                        Image(systemName: "magnifyingglass")
                        TextField("Search downloads", text: $filter)
                            .autocorrectionDisabled()
                        if !filter.isEmpty {
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .accessibilityLabel("Clear search").buttonStyle(.borderless)
                        }
                    }
                    .padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .listRowSeparator(.hidden)
                    Text("\(downloads.tracks.count) saved · \(ByteCountFormatter.string(fromByteCount: downloads.bytesUsed, countStyle: .file))")
                        .font(.subheadline).foregroundStyle(.secondary).listRowSeparator(.hidden)
                    trackSection(filteredDownloads, empty: "No songs match your search.")
                } else if downloads.queue.isEmpty && downloads.failures.isEmpty {
                    trackSection([], empty: "Open a song’s menu and choose Download to listen offline.")
                }
            case .playlists:
                ForEach(playlists) { playlist in
                    NavigationLink { PlaylistDetailView(id: playlist.id) } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: playlist.artworkUrl.flatMap(URL.init(string:)), size: 52, cornerRadius: 8, placeholderKey: playlist.name)
                            VStack(alignment: .leading) {
                                Text(playlist.name).font(.body.weight(.medium))
                                Text("\(playlist.trackCount) songs").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { playlists[$0].id }
                    playlists.remove(atOffsets: offsets)
                    Task { for id in ids { try? await api.deletePlaylist(id) } }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Library")
        .toolbar {
            if section == .playlists {
                Button { creating = true } label: { Image(systemName: "plus") }.accessibilityLabel("New playlist")
            }
        }
        .alert("New playlist", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName
                newName = ""
                Task {
                    _ = try? await api.createPlaylist(name: name)
                    await load()
                }
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
        .onChange(of: downloads.tracks.isEmpty) { _, empty in if empty { filter = "" } }
        .refreshable { await load() }
        .task(id: section) { await load() }
        .contentMargins(.bottom, 80, for: .scrollContent)
    }

    @ViewBuilder
    private func trackSection(_ tracks: [Track], empty: String) -> some View {
        if tracks.isEmpty {
            ContentUnavailableView(section.rawValue, systemImage: section == .liked ? "heart" : "arrow.down.circle", description: Text(empty))
                .listRowBackground(Color.clear)
        } else {
            HStack {
                Button { player.play(tracks, radio: section != .downloads) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { player.play(tracks.shuffled(), radio: section != .downloads) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                if section == .liked { DownloadAllButton(tracks: tracks) }
            }
            .listRowSeparator(.hidden)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, play: {
                    player.play(tracks, startAt: index, radio: section != .downloads)
                })
                .swipeActions {
                    if section == .liked {
                        Button("Unlike", systemImage: "heart.slash", role: .destructive) { player.toggleLike(track) }
                    }
                }
            }
        }
    }

    private func load() async {
        do {
            switch section {
            case .liked:
                liked = try await api.library()
                player.updateLibrary(liked)
            case .playlists: playlists = try await api.playlists()
            case .downloads: downloads.refresh()
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct DownloadActivity: View {
    @Environment(DownloadManager.self) private var downloads
    @State private var expanded = false

    var body: some View {
        if let active = downloads.queue.first {
            HStack {
                ProgressView()
                VStack(alignment: .leading) {
                    Text(active.title).lineLimit(1)
                    Text("Downloading · \(downloads.queue.count) left").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                cancelButton(active)
            }
            if downloads.queue.count > 1 {
                DisclosureGroup("Up next (\(downloads.queue.count - 1))", isExpanded: $expanded) {
                    ForEach(downloads.queue.dropFirst()) { track in
                        HStack {
                            Text(track.title).lineLimit(1)
                            Spacer()
                            cancelButton(track)
                        }
                    }
                    Button("Cancel all", role: .destructive) { downloads.cancelAll() }.buttonStyle(.borderless)
                }
            }
        }
        if !downloads.failures.isEmpty {
            HStack {
                Text("Failed downloads").font(.headline)
                Spacer()
                Button("Retry all") { downloads.download(downloads.failures.map(\.track)) }.buttonStyle(.borderless)
            }
            ForEach(downloads.failures) { failure in
                HStack {
                    VStack(alignment: .leading) {
                        Text(failure.track.title).lineLimit(1)
                        Text(failure.message).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Retry") { downloads.download(failure.track) }.buttonStyle(.bordered)
                    cancelButton(failure.track)
                }
            }
        }
    }

    private func cancelButton(_ track: Track) -> some View {
        Button { downloads.cancel(track) } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(downloads.isQueued(track) ? "Cancel \(track.title)" : "Dismiss \(track.title)")
    }
}

struct PlaylistDetailView: View {
    @Environment(APIClient.self) private var api
    let id: Int
    @State private var playlist: PlaylistDetail?
    @State private var error: String?

    var body: some View {
        Group {
            if let playlist {
                TrackListView(title: playlist.name, subtitle: "\(playlist.trackCount) songs", tracks: playlist.tracks) { offsets in
                    let removed = offsets.sorted(by: >).map { ($0, playlist.tracks[$0].id) }
                    Task {
                        for (index, trackId) in removed {
                            self.playlist = try? await api.removeFromPlaylist(id, trackId: trackId, index: index)
                        }
                    }
                }
            } else if let error {
                ErrorBanner(message: error)
            } else {
                ProgressView()
            }
        }
        .task {
            do { playlist = try await api.playlist(id) } catch { self.error = error.localizedDescription }
        }
    }
}
