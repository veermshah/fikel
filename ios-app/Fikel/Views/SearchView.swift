import SwiftUI

struct SearchView: View {
    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var model = SearchViewModel()

    var body: some View {
        List {
            Section {
                Picker("Mode", selection: $model.mode) {
                    ForEach(SearchViewModel.Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.mode == .vibe {
                    Text("Describe a sound, like “rainy day lo-fi piano” or “aggressive gym phonk”. Vibe Search matches the audio of tracks Fikel has analyzed.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .listRowBackground(Color.clear)

            if let error = model.error, model.mode != .downloads {
                Text(error).foregroundStyle(.red)
            }
            switch model.mode {
            case .downloads:
                let matches = downloads.matching(model.query)
                if matches.isEmpty {
                    ContentUnavailableView("No matching downloads", systemImage: "arrow.down.circle")
                } else {
                    LocalSongs(tracks: matches)
                }
            case .standard: standardResults
            case .vibe: vibeResults
            }
        }
        .listStyle(.plain)
        .navigationTitle("Search")
        .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always), prompt: model.mode == .vibe ? "Describe a vibe" : "Songs, artists, albums")
        .onChange(of: model.query) { model.search(api: api) }
        .onChange(of: model.mode) { model.search(api: api, debounce: false) }
        .onSubmit(of: .search) { model.search(api: api, debounce: false) }
        .overlay { if model.isLoading { ProgressView() } }
        .contentMargins(.bottom, 80, for: .scrollContent)
    }

    @ViewBuilder private var standardResults: some View {
        if let results = model.results {
            if !results.songs.isEmpty {
                Section("Songs") {
                    ForEach(results.songs) { track in
                        TrackRow(track: track, play: { player.startRadio(from: track) })
                    }
                }
            }
            if !results.artists.isEmpty {
                Section("Artists") {
                    ForEach(results.artists.filter { $0.id != nil }, id: \.id) { artist in
                        NavigationLink { ArtistDetailView(id: artist.id!, name: artist.name ?? "") } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: artist.thumbnail.flatMap(URL.init(string:)), size: 48, cornerRadius: 24, placeholderKey: artist.name ?? "")
                                Text(artist.name ?? "Unknown")
                            }
                        }
                    }
                }
            }
            if !results.albums.isEmpty {
                Section("Albums") {
                    ForEach(results.albums.filter { $0.id != nil }, id: \.id) { album in
                        NavigationLink { AlbumDetailView(id: album.id!) } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: album.thumbnail.flatMap(URL.init(string:)), size: 48, cornerRadius: 6, placeholderKey: album.title ?? "")
                                VStack(alignment: .leading) {
                                    Text(album.title ?? "Unknown").lineLimit(1)
                                    Text([album.artist, album.year].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if !results.playlists.isEmpty {
                Section("Playlists") {
                    ForEach(results.playlists.filter { $0.id != nil }, id: \.id) { playlist in
                        NavigationLink { RemotePlaylistView(id: playlist.id!, title: playlist.title ?? "Playlist") } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: playlist.thumbnail.flatMap(URL.init(string:)), size: 48, cornerRadius: 6, placeholderKey: playlist.title ?? "")
                                VStack(alignment: .leading) {
                                    Text(playlist.title ?? "Playlist").lineLimit(1)
                                    Text(playlist.author ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        } else if model.query.isEmpty {
            ContentUnavailableView("Search YouTube Music", systemImage: "magnifyingglass", description: Text("Find any song, then start a radio from it."))
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder private var vibeResults: some View {
        if let vibe = model.vibe {
            if vibe.mode == "tags" {
                Text("Genre matches from ListenBrainz.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if vibe.mode == "text" {
                Text("No analyzed tracks yet, so these are text matches. Play or download music and Fikel will analyze it in the background.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(vibe.tracks.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, subtitle: track.similarity.map { "\(track.artist) · \(Int($0 * 100))% match" })
                    .onTapGesture { player.play(vibe.tracks, startAt: index) }
            }
        }
    }
}

struct AlbumDetailView: View {
    @Environment(APIClient.self) private var api
    let id: String
    @State private var album: AlbumDetail?
    @State private var error: String?

    var body: some View {
        Group {
            if let album {
                TrackListView(title: album.title ?? "Album", subtitle: [album.artist, album.year].compactMap { $0 }.joined(separator: " · "),
                              artworkURL: album.thumbnail.flatMap(URL.init(string:)), tracks: album.tracks)
            } else if let error {
                ErrorBanner(message: error)
            } else {
                ProgressView()
            }
        }
        .task {
            do { album = try await api.album(id) } catch { self.error = error.localizedDescription }
        }
    }
}

struct ArtistDetailView: View {
    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    let id: String
    let name: String
    @State private var artist: ArtistDetail?
    @State private var error: String?

    var body: some View {
        List {
            if let artist {
                Section {
                    VStack(spacing: 12) {
                        ArtworkView(url: artist.thumbnail.flatMap(URL.init(string:)), size: 180, cornerRadius: 90, placeholderKey: name)
                        Text(artist.name ?? name).font(.largeTitle.bold())
                        if let first = artist.songs.first {
                            Button { player.startRadio(from: first) } label: { Label("Artist Radio", systemImage: "dot.radiowaves.left.and.right") }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .foregroundStyle(.black)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section("Top songs") {
                    ForEach(Array(artist.songs.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track).onTapGesture { player.play(artist.songs, startAt: index) }
                    }
                }
                if !artist.albums.isEmpty {
                    Section("Albums") {
                        ForEach(artist.albums.filter { $0.id != nil }, id: \.id) { album in
                            NavigationLink(album.title ?? "Album") { AlbumDetailView(id: album.id!) }
                        }
                    }
                }
            } else if let error {
                ErrorBanner(message: error)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do { artist = try await api.artist(id) } catch { self.error = error.localizedDescription }
        }
    }
}

/// Resolves the YouTube Music artist page behind a song's artist credit.
struct TrackArtistView: View {
    @Environment(APIClient.self) private var api
    let track: Track
    @State private var artist: ArtistSummary?
    @State private var error: String?

    var body: some View {
        Group {
            if let id = artist?.id {
                ArtistDetailView(id: id, name: artist?.name ?? track.artist)
            } else if let error {
                ErrorBanner(message: error)
            } else {
                ProgressView()
            }
        }
        .task(id: track.id) {
            do { artist = try await api.artist(for: track.id) } catch { self.error = "Couldn’t find \(track.artist) on YouTube Music." }
        }
    }
}

struct RemotePlaylistView: View {
    @Environment(APIClient.self) private var api
    let id: String
    let title: String
    @State private var playlist: RemotePlaylistDetail?
    @State private var error: String?

    var body: some View {
        Group {
            if let playlist {
                TrackListView(title: playlist.title ?? title, tracks: playlist.tracks)
            } else if let error {
                ErrorBanner(message: error)
            } else {
                ProgressView()
            }
        }
        .task {
            do { playlist = try await api.remotePlaylist(id) } catch { self.error = error.localizedDescription }
        }
    }
}
