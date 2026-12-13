import SwiftUI

struct HomeView: View {
    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    @State private var model = HomeViewModel()
    @State private var recentPlaylists: [PlaylistSummary] = []
    @State private var showingImport = false

    var body: some View {
        @Bindable var player = player
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Picker("Exploration", selection: Binding(
                    get: { ExplorationLevel.nearest(player.exploration) },
                    set: { player.exploration = $0.rawValue }
                )) {
                    ForEach(ExplorationLevel.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if let home = model.home {
                    if home.needsImport {
                        ImportCallout { showingImport = true }
                    }
                    if !home.mixes.isEmpty || !recentPlaylists.isEmpty {
                        quickPicks(mixes: home.mixes)
                    }
                    if let first = home.mixes.first {
                        FeaturedMixCard(mix: first)
                            .padding(.horizontal)
                    }
                    ForEach(home.mixes.dropFirst()) { mix in
                        MixShelf(mix: mix)
                    }
                    if let artists = home.topArtists, !artists.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your top artists").font(.title3.bold())
                            Text(artists.joined(separator: " · ")).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal)
                    }
                } else if let error = model.error {
                    ErrorBanner(message: error) { Task { await reload() } }
                        .padding(.top, 60)
                } else {
                    ProgressView("Building your mixes…").frame(maxWidth: .infinity).padding(.top, 80)
                }
            }
            .padding(.vertical)
            .padding(.bottom, 80)
        }
        .background(Theme.background)
        .navigationTitle("Fikel")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingImport = true } label: { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel("Import from YouTube Music")
            }
        }
        .refreshable { await reload(refresh: true) }
        .task(id: player.exploration) { await reload() }
        .sheet(isPresented: $showingImport, onDismiss: { Task { await reload(refresh: true) } }) { ImportView() }
        .overlay(alignment: .top) {
            if model.isLoading && model.home != nil { ProgressView().padding(.top, 4) }
        }
    }

    private func reload(refresh: Bool = false) async {
        async let loadHome: Void = model.load(api: api, exploration: player.exploration, refresh: refresh)
        if let playlists = try? await api.playlists(), !Task.isCancelled {
            recentPlaylists = Array(playlists.prefix(3))
        }
        await loadHome
    }

    private func quickPicks(mixes: [Mix]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick picks").font(.title3.bold())
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(recentPlaylists) { playlist in
                    NavigationLink {
                        PlaylistDetailView(id: playlist.id)
                    } label: {
                        quickPick(playlist.name, artwork: playlist.artworkUrl.flatMap(URL.init(string:)))
                    }
                }
                ForEach(mixes.prefix(3)) { mix in
                    NavigationLink {
                        TrackListView(title: mix.title, subtitle: mix.subtitle, tracks: mix.tracks)
                    } label: {
                        quickPick(mix.title, artwork: mix.tracks.first?.artworkURL)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
    }

    private func quickPick(_ title: String, artwork: URL?) -> some View {
        HStack(spacing: 8) {
            ArtworkView(url: artwork, size: 44, cornerRadius: 5, placeholderKey: title)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ImportCallout: View {
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles").font(.title).foregroundStyle(.white)
            Text("Bring your taste with you").font(.title2.bold()).foregroundStyle(.white)
            Text("Import your YouTube Music history from Google Takeout or paste a playlist link. Fikel builds your mixes from it.")
                .foregroundStyle(.white.opacity(0.85))
            Button(action: action) { Text("Import now").bold().frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
                .controlSize(.large)
        }
        .padding(20)
        .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal)
    }
}

private struct FeaturedMixCard: View {
    @Environment(PlayerService.self) private var player
    let mix: Mix

    var body: some View {
        NavigationLink {
            TrackListView(title: mix.title, subtitle: mix.subtitle, tracks: mix.tracks)
        } label: {
            ZStack(alignment: .bottomLeading) {
                HStack(spacing: -30) {
                    ForEach(mix.tracks.prefix(4)) { track in
                        ArtworkView(url: track.artworkURL, size: 110, cornerRadius: 12, placeholderKey: track.id)
                            .shadow(color: .black.opacity(0.4), radius: 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
                .padding(.bottom, 70)
                .opacity(0.9)
                VStack(alignment: .leading, spacing: 4) {
                    Text(mix.title).font(.title.bold())
                    Text(mix.subtitle ?? "").font(.subheadline).foregroundStyle(.white.opacity(0.8))
                }
                .foregroundStyle(.white)
                .padding(18)
                Button { player.play(mix.tracks) } label: {
                    Image(systemName: "play.fill").font(.title2).foregroundStyle(.black)
                        .frame(width: 56, height: 56).background(.white, in: Circle())
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(18)
            }
            .frame(height: 220)
            .background(Theme.gradient(for: mix.id), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct MixShelf: View {
    @Environment(PlayerService.self) private var player
    let mix: Mix

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                TrackListView(title: mix.title, subtitle: mix.subtitle, tracks: mix.tracks)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mix.title).font(.title3.bold())
                        if let subtitle = mix.subtitle, !subtitle.isEmpty {
                            Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(mix.tracks.enumerated()), id: \.element.id) { index, track in
                        Button { player.play(mix.tracks, startAt: index) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: track.artworkURL, size: 140, cornerRadius: 10, placeholderKey: track.id)
                                Text(track.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 140)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenuItems(track: track) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}
