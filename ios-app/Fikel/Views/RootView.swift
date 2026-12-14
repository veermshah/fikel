import SwiftUI

struct RootView: View {
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var showingNowPlaying = false
    @State private var playlistPresenter = AddToPlaylistPresenter.shared

    var body: some View {
        TabView {
            NavigationStack { HomeView() }
                .tabItem { Label("Home", systemImage: "house.fill") }
            NavigationStack { SearchView() }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            NavigationStack { LibraryView() }
                .tabItem { Label("Library", systemImage: "square.stack.fill") }
                .badge(downloads.failures.count)
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil {
                MiniPlayerView()
                    .onTapGesture { showingNowPlaying = true }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 54)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .alert("Downloads", isPresented: Binding(get: { downloads.lastError != nil }, set: { if !$0 { downloads.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(downloads.lastError ?? "")
        }
        .animation(.spring(duration: 0.35), value: player.current?.id)
        .sheet(isPresented: $showingNowPlaying) {
            NowPlayingView().presentationDragIndicator(.visible)
        }
        .sheet(item: $playlistPresenter.track) { track in
            AddToPlaylistView(track: track).presentationDetents([.medium, .large])
        }
    }
}

struct MiniPlayerView: View {
    @Environment(PlayerService.self) private var player

    var body: some View {
        if let track = player.current {
            HStack(spacing: 12) {
                ArtworkView(url: track.artworkURL, size: 44, cornerRadius: 6, placeholderKey: track.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { player.toggleLike(track) } label: {
                    Image(systemName: player.isLiked(track) ? "heart.fill" : "heart")
                        .foregroundStyle(player.isLiked(track) ? Theme.accent : .primary)
                }
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                }
                Button { player.next() } label: { Image(systemName: "forward.fill") }
            }
            .buttonStyle(.plain)
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    Capsule().fill(Theme.accent)
                        .frame(width: proxy.size.width * (player.duration > 0 ? min(player.position / player.duration, 1) : 0), height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 12)
            }
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        }
    }
}

struct AddToPlaylistView: View {
    @Environment(APIClient.self) private var api
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var playlists: [PlaylistSummary] = []
    @State private var newName = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section("New playlist") {
                    HStack {
                        TextField("Name", text: $newName)
                        Button("Create") {
                            Task {
                                await perform { _ = try await api.createPlaylist(name: newName, trackIds: [track.id]) }
                            }
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section("Your playlists") {
                    ForEach(playlists) { playlist in
                        Button {
                            Task { await perform { _ = try await api.addToPlaylist(playlist.id, trackIds: [track.id]) } }
                        } label: {
                            LabeledContent(playlist.name, value: "\(playlist.trackCount)")
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Add “\(track.title)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { playlists = (try? await api.playlists()) ?? [] }
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        do {
            try await action()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
