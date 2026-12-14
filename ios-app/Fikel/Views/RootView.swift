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
        Group {
            if #available(iOS 26.1, *) {
                tabs.tabViewBottomAccessory(isEnabled: player.current != nil) { miniPlayer }
            } else {
                tabs.safeAreaInset(edge: .bottom, spacing: 0) {
                    if player.current != nil {
                        miniPlayer
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .padding(.horizontal, 8)
                            .padding(.bottom, 54)
                    }
                }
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
    let expand: () -> Void

    var body: some View {
        if let track = player.current {
            HStack(spacing: 0) {
                Button(action: expand) {
                    HStack(spacing: 10) {
                        ArtworkView(url: track.artworkURL, size: 38, cornerRadius: 5, placeholderKey: track.id)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    Capsule().fill(Theme.accent)
                        .frame(width: proxy.size.width * (player.duration > 0 ? min(player.position / player.duration, 1) : 0), height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 12)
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
