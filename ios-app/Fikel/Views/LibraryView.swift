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

    var body: some View {
        List {
            Picker("Section", selection: $section) {
                ForEach(Section.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if let error, section != .downloads {
                ErrorBanner(message: error) { Task { await load() } }
            }
            switch section {
            case .liked: trackSection(liked, empty: "Songs you like show up here.")
            case .downloads: trackSection(downloads.tracks, empty: "Download songs to listen offline.")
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
                Button { player.play(tracks) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { player.play(tracks.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .listRowSeparator(.hidden)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track).onTapGesture { player.play(tracks, startAt: index) }
            }
        }
    }

    private func load() async {
        do {
            switch section {
            case .liked:
                liked = try await api.library()
                player.likedIds.formUnion(liked.map(\.id))
            case .playlists: playlists = try await api.playlists()
            case .downloads: downloads.refresh()
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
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
