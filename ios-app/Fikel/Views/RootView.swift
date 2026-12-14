import AVKit
import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var showingNowPlaying = false
    @State private var playlistPresenter = AddToPlaylistPresenter.shared

    private var miniPlayer: some View {
        MiniPlayerView { showingNowPlaying = true }
    }

    private var tabs: some View {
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
    }

    var body: some View {
        tabs
        .contentMargins(.bottom, player.current == nil ? 0 : 72, for: .scrollContent)
        .overlay(alignment: .bottom) {
            if player.current != nil {
                miniPlayer
                    .padding(.horizontal, 8)
                    .padding(.bottom, 58)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { player.updateActivity() }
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
        .sheet(item: Binding(get: { showingNowPlaying ? nil : playlistPresenter.track }, set: { playlistPresenter.track = $0 })) { track in
            AddToPlaylistView(track: track).presentationDetents([.medium, .large])
        }
    }
}

struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = UIColor(Theme.accent)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct MiniPlayerView: View {
    @Environment(PlayerService.self) private var player
    @State private var tint = Color(white: 0.2)
    let expand: () -> Void

    var body: some View {
        if let track = player.current {
            HStack(spacing: 0) {
                Button(action: expand) {
                    HStack(spacing: 10) {
                        ArtworkView(url: track.artworkURL, size: 40, cornerRadius: 4, placeholderKey: track.id)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                            Text(track.artist).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                AudioRoutePicker().frame(width: 44, height: 44)
                Button { player.togglePlayPause() } label: {
                    Group {
                        if player.isBuffering { ProgressView() }
                        else { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title3) }
                    }
                    .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying || player.isBuffering ? "Pause" : "Play")
                Button { player.next() } label: { Image(systemName: "forward.fill").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next song")
            }
            .buttonStyle(.plain)
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white)
                            .frame(width: proxy.size.width * (player.duration > 0 ? min(player.position / player.duration, 1) : 0))
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 8)
            }
            .background {
                LinearGradient(colors: [tint, tint.opacity(0.75)], startPoint: .leading, endPoint: .trailing)
                    .overlay(Color.black.opacity(0.25))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
            .task(id: track.artworkURL) {
                if let color = await ArtworkTint.color(for: track.artworkURL) {
                    withAnimation(.easeInOut(duration: 0.5)) { tint = color }
                }
            }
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
