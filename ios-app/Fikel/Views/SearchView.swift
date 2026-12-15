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
    @State private var showFullBio = false

    var body: some View {
        ScrollView {
            if let artist {
                VStack(alignment: .leading, spacing: 28) {
                    header(artist)
                    if !artist.songs.isEmpty { topSongs(artist) }
                    albumShelf("Albums", artist.albums)
                    albumShelf("Singles & EPs", artist.singles ?? [])
                    relatedShelf(artist.related ?? [])
                    if let bio = artist.description, !bio.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("About").font(.title2.bold())
                            Text(bio)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.7))
                                .lineLimit(showFullBio ? nil : 4)
                                .onTapGesture { withAnimation { showFullBio.toggle() } }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 24)
            } else if let error {
                ErrorBanner(message: error).padding(.top, 120)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 160)
            }
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            do { artist = try await api.artist(id) } catch { self.error = error.localizedDescription }
        }
    }

    private func header(_ artist: ArtistDetail) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Color.clear
                .frame(height: 380)
                .overlay {
                    AsyncImage(url: artist.thumbnail.flatMap(URL.init(string:))) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else { Theme.gradient(for: name) }
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.6), .black], startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(artist.name ?? name)
                            .font(.system(size: 44, weight: .black))
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                        if let subscribers = artist.subscribers {
                            Text("\(subscribers) subscribers").font(.subheadline).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(.horizontal, 16)
                }
            HStack(spacing: 10) {
                Button { player.play(artist.songs.shuffled()) } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.subheadline.bold())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .frame(height: 40)
                        .background(.white, in: Capsule())
                }
                if let first = artist.songs.first {
                    Button { player.startRadio(from: first) } label: {
                        Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 20)
                            .frame(height: 40)
                            .overlay(Capsule().stroke(.white.opacity(0.35)))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(artist.songs.isEmpty)
            .padding(.horizontal, 16)
        }
    }

    private func topSongs(_ artist: ArtistDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Top songs").font(.title2.bold())
                Spacer()
                if let playlist = artist.songsPlaylistId {
                    NavigationLink {
                        RemotePlaylistView(id: playlist, title: "\(artist.name ?? name) · Songs")
                    } label: {
                        Text("Show all").font(.footnote.bold())
                            .padding(.horizontal, 12).frame(height: 30)
                            .overlay(Capsule().stroke(.white.opacity(0.35)))
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(Array(artist.songs.enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, subtitle: track.album ?? track.artist, play: { player.play(artist.songs, startAt: index) })
            }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func albumShelf(_ title: String, _ albums: [AlbumSummary]) -> some View {
        let items = albums.filter { $0.id != nil }
        if !items.isEmpty {
            shelf(title) {
                ForEach(items, id: \.id) { album in
                    NavigationLink { AlbumDetailView(id: album.id!) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(url: album.thumbnail.flatMap(URL.init(string:)), size: 150, cornerRadius: 6, placeholderKey: album.id!)
                            Text(album.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(album.year ?? "").font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        .frame(width: 150, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func relatedShelf(_ artists: [ArtistSummary]) -> some View {
        let items = artists.filter { $0.id != nil }
        if !items.isEmpty {
            shelf("Fans might also like") {
                ForEach(items, id: \.id) { related in
                    NavigationLink { ArtistDetailView(id: related.id!, name: related.name ?? "") } label: {
                        VStack(spacing: 8) {
                            ArtworkView(url: related.thumbnail.flatMap(URL.init(string:)), size: 130, cornerRadius: 65, placeholderKey: related.id!)
                            Text(related.name ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                        }
                        .frame(width: 130)
                    }
                }
            }
        }
    }

    private func shelf<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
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
