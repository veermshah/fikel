import SwiftUI

struct HomeView: View {
    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @AppStorage("showDownloads") private var showDownloads = false
    @State private var model = HomeViewModel()
    @State private var recentPlaylists: [PlaylistSummary] = []
    @State private var showingImport = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").font(.title2.weight(.black)).foregroundStyle(Theme.gradient)
                    Text("Fikel").font(.system(size: 26, weight: .heavy)).tracking(-0.6)
                    Spacer()
                    AudioRoutePicker().frame(width: 40, height: 40)
                    Button { showingImport = true } label: {
                        Image(systemName: "square.and.arrow.down").font(.title3).frame(width: 40, height: 40)
                    }
                    .accessibilityLabel("Import from YouTube Music")
                }
                .padding(.horizontal)
                .padding(.bottom, -14)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if !downloads.tracks.isEmpty || showDownloads {
                            Button { showDownloads.toggle() } label: {
                                Label("Downloads", systemImage: "arrow.down.circle.fill")
                                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 9)
                                    .foregroundStyle(showDownloads ? Color.black : .white)
                                    .background(showDownloads ? Color.white : Theme.chip, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        ForEach(ExplorationLevel.allCases) { level in
                            let selected = !showDownloads && ExplorationLevel.nearest(player.exploration) == level
                            Button {
                                showDownloads = false
                                player.exploration = level.rawValue
                            } label: {
                                Text(level.label).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .foregroundStyle(selected ? Color.black : .white)
                                    .background(selected ? Color.white : Theme.chip, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal)
                }

                if showDownloads || (model.home == nil && model.error != nil && !downloads.tracks.isEmpty) {
                    VStack(spacing: 12) {
                        if !showDownloads, let error = model.error {
                            ErrorBanner(message: "Can’t reach your Fikel server, so Home is showing downloads. \(error)") {
                                Task { await reload() }
                            }
                        }
                        HStack {
                            Text("On this iPhone").font(.title.bold())
                            Spacer()
                            Button("Shuffle") { player.play(downloads.tracks.shuffled(), radio: false) }
                                .disabled(downloads.tracks.isEmpty)
                        }
                        if downloads.tracks.isEmpty {
                            Text("Download songs from the song menu to play them offline.").foregroundStyle(.secondary)
                        }
                        LazyVStack(spacing: 12) { LocalSongs(tracks: downloads.tracks) }
                    }
                    .padding(.horizontal)
                } else if let home = model.home {
                    let picks = HomeView.picks(from: home.mixes)
                    if !picks.isEmpty { quickPicks(picks) }
                    if home.needsImport { ImportCallout { showingImport = true } }
                    if !recentPlaylists.isEmpty { playlists }
                    ForEach(home.mixes) { mix in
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
        .background(alignment: .top) {
            LinearGradient(colors: [Theme.accent2.opacity(0.35), Theme.accent.opacity(0.08), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 360)
                .ignoresSafeArea()
        }
        .background(Theme.background)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await reload(refresh: true) }
        .task(id: showDownloads ? nil : player.exploration) { await reload() }
        .sheet(isPresented: $showingImport, onDismiss: { Task { await reload(refresh: true) } }) { ImportView() }
    }

    private func reload(refresh: Bool = false) async {
        guard !showDownloads else { return }
        async let loadHome: Void = model.load(api: api, exploration: player.exploration, refresh: refresh)
        if let playlists = try? await api.playlists(), !Task.isCancelled {
            recentPlaylists = Array(playlists.prefix(3))
        }
        await loadHome
    }

    // Interleave mixes so the first page reflects several listening habits.
    static func picks(from mixes: [Mix]) -> [Track] {
        var seen = Set<String>()
        var tracks: [Track] = []
        let shelves = mixes.map { mix in
            mix.tracks.filter { $0.cached == true } + mix.tracks.filter { $0.cached != true }
        }
        for index in 0..<(shelves.map { $0.count }.max() ?? 0) {
            for shelf in shelves where shelf.indices.contains(index) {
                let track = shelf[index]
                if seen.insert(track.id).inserted { tracks.append(track) }
                if tracks.count == 20 { return tracks }
            }
        }
        return tracks
    }

    private func quickPicks(_ tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start radio from a song").font(.footnote).foregroundStyle(.white.opacity(0.6))
                    Text("Quick picks").font(.system(size: 26, weight: .bold))
                }
                Spacer()
                Button("Play all") { player.play(tracks) }
                    .font(.subheadline.bold()).buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.white)
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(stride(from: 0, to: tracks.count, by: 4)), id: \.self) { start in
                        VStack(spacing: 14) {
                            ForEach(tracks.dropFirst(start).prefix(4)) { track in
                                TrackRow(track: track, play: { player.startRadio(from: track) })
                            }
                        }
                        .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.88, 440) }
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
        .task(id: tracks.prefix(4).map(\.id)) {
            for track in tracks.prefix(4) where track.cached != true && !downloads.isDownloaded(track) {
                guard !Task.isCancelled else { return }
                try? await api.prepare(track.id)
            }
        }
    }

    private var playlists: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your playlists").font(.system(size: 22, weight: .bold))
            ForEach(recentPlaylists) { playlist in
                NavigationLink {
                    PlaylistDetailView(id: playlist.id)
                } label: {
                    quickPick(playlist.name, artwork: playlist.artworkUrl.flatMap(URL.init(string:)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
    }

    private func quickPick(_ title: String, artwork: URL?) -> some View {
        HStack(spacing: 8) {
            ArtworkView(url: artwork, size: 52, cornerRadius: 0, placeholderKey: title)
            Text(title).font(.subheadline.weight(.bold)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                        Text(mix.title).font(.system(size: 22, weight: .bold))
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
                                ArtworkView(url: track.artworkURL, size: 158, cornerRadius: 4, placeholderKey: track.id)
                                Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            }
                            .frame(width: 158, alignment: .leading)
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
