import SwiftUI

struct NowPlayingView: View {
    enum Panel { case artwork, lyrics, queue }

    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var panel: Panel = .artwork
    @State private var scrubbing: Double?

    var body: some View {
        if let track = player.current {
            VStack(spacing: 20) {
                Group {
                    switch panel {
                    case .artwork:
                        ArtworkView(url: track.artworkURL, cornerRadius: 18, placeholderKey: track.id)
                            .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                            .scaleEffect(player.isPlaying ? 1 : 0.9)
                            .animation(.spring(duration: 0.4), value: player.isPlaying)
                            .padding(.horizontal, 8)
                            .frame(maxHeight: .infinity)
                    case .lyrics: LyricsView(track: track)
                    case .queue: QueueView()
                    }
                }
                .frame(maxHeight: .infinity)

                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.title2.bold()).lineLimit(1)
                        Text(track.artist).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { player.toggleLike(track) } label: {
                        Image(systemName: player.isLiked(track) ? "heart.fill" : "heart").font(.title2)
                            .foregroundStyle(player.isLiked(track) ? Theme.accent : .primary)
                            .symbolEffect(.bounce, value: player.isLiked(track))
                    }
                }

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(get: { scrubbing ?? player.position }, set: { scrubbing = $0 }),
                        in: 0 ... max(player.duration, 1)
                    ) { editing in
                        if !editing, let target = scrubbing {
                            player.seek(to: target)
                            scrubbing = nil
                        }
                    }
                    HStack {
                        Text((scrubbing ?? player.position).mmss)
                        Spacer()
                        if player.isBuffering { ProgressView().controlSize(.mini) }
                        Spacer()
                        Text("-" + max(player.duration - (scrubbing ?? player.position), 0).mmss)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                HStack {
                    Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                    Spacer()
                    Button { player.togglePlayPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 72))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    Spacer()
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                }
                .padding(.horizontal, 30)

                HStack {
                    panelButton(.lyrics, icon: "quote.bubble")
                    Spacer()
                    Button {
                        if downloads.isQueued(track) { downloads.cancel(track) }
                        else if downloads.isDownloaded(track) { downloads.remove(track) }
                        else { downloads.download(track) }
                    } label: {
                        if downloads.isQueued(track) {
                            Image(systemName: "stop.circle").accessibilityLabel("Cancel download")
                        } else {
                            Image(systemName: downloads.isDownloaded(track) ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .accessibilityLabel(downloads.isDownloaded(track) ? "Remove download" : "Download")
                        }
                    }
                    Spacer()
                    Button { AddToPlaylistPresenter.shared.track = track } label: { Image(systemName: "text.badge.plus") }
                    Spacer()
                    Toggle(isOn: Binding(get: { player.allowsRadio && player.autoplay }, set: { player.autoplay = $0 })) {
                        Image(systemName: "infinity")
                    }
                    .toggleStyle(.button)
                    .disabled(!player.allowsRadio)
                    .accessibilityLabel("Autoplay radio")
                    Spacer()
                    panelButton(.queue, icon: "list.bullet")
                }
                .font(.title3)
                .padding(.horizontal, 8)
            }
            .padding(24)
            .buttonStyle(.plain)
            .background {
                ZStack {
                    ArtworkView(url: track.artworkURL, cornerRadius: 0, placeholderKey: track.id)
                        .scaledToFill()
                        .blur(radius: 80)
                        .opacity(0.55)
                    Color.black.opacity(0.35)
                }
                .ignoresSafeArea()
            }
        } else {
            ContentUnavailableView("Nothing playing", systemImage: "music.note")
        }
    }

    private func panelButton(_ target: Panel, icon: String) -> some View {
        Button {
            withAnimation(.spring(duration: 0.3)) { panel = panel == target ? .artwork : target }
        } label: {
            Image(systemName: icon).foregroundStyle(panel == target ? Theme.accent : .primary)
        }
    }
}

struct LyricsView: View {
    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    let track: Track
    @State private var lyrics: LyricsResponse?
    @State private var failed = false

    var body: some View {
        Group {
            if let lyrics, lyrics.synced {
                let active = activeIndex(in: lyrics.lines)
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.title2.bold())
                                    .foregroundStyle(index == active ? .white : .white.opacity(0.35))
                                    .scaleEffect(index == active ? 1.0 : 0.97, anchor: .leading)
                                    .id(index)
                                    .onTapGesture { player.seek(to: line.time) }
                            }
                        }
                        .padding(.vertical, 120)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: active) { _, value in
                        withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(value, anchor: .center) }
                    }
                    .animation(.easeInOut(duration: 0.25), value: active)
                }
            } else if let lyrics, let plain = lyrics.plain, !plain.isEmpty {
                ScrollView { Text(plain).font(.title3).frame(maxWidth: .infinity, alignment: .leading) }
            } else if lyrics?.instrumental == true {
                ContentUnavailableView("Instrumental", systemImage: "pianokeys")
            } else if lyrics != nil || failed {
                ContentUnavailableView("No lyrics found", systemImage: "quote.bubble")
            } else {
                ProgressView()
            }
        }
        .task(id: track.id) {
            lyrics = nil
            failed = false
            do { lyrics = try await api.lyrics(for: track.id) } catch { failed = true }
        }
    }

    private func activeIndex(in lines: [LyricLine]) -> Int {
        let now = player.position + 0.3
        return (lines.lastIndex { $0.time <= now }) ?? 0
    }
}

struct QueueView: View {
    @Environment(PlayerService.self) private var player

    var body: some View {
        List {
            Section("Up next") {
                ForEach(player.upcoming) { track in
                    TrackRow(track: track)
                }
                .onDelete { player.removeFromQueue(at: $0) }
                .onMove { player.moveInQueue(from: $0, to: $1) }
            }
            if player.autoplay {
                Section {
                    Label("Autoplay keeps adding radio picks when the queue runs low", systemImage: "infinity")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
    }
}
