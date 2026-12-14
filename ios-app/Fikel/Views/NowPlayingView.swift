import SwiftUI

struct NowPlayingView: View {
    enum Panel { case artwork, lyrics, queue }

    @Environment(\.dismiss) private var dismiss
    @State private var playlistPresenter = AddToPlaylistPresenter.shared
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var panel: Panel = .artwork
    @State private var scrubbing: Double?

    var body: some View {
        if let track = player.current {
            VStack(spacing: 12) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Minimize player")
                    Spacer()
                    AudioRoutePicker().frame(width: 44, height: 44)
                    TrackMenu(track: track) {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                }
                .font(.title3)

                Group {
                    switch panel {
                    case .artwork:
                        ArtworkView(url: track.artworkURL, cornerRadius: 8, placeholderKey: track.id)
                            .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                            .scaleEffect(player.isPlaying ? 1 : 0.9)
                            .animation(.spring(duration: 0.4), value: player.isPlaying)
                            .padding(.horizontal, 2)
                            .frame(maxHeight: .infinity)
                    case .lyrics: LyricsView(track: track).id(track.id)
                    case .queue: QueueView()
                    }
                }
                .frame(maxHeight: .infinity)

                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.title2.bold()).lineLimit(1)
                        Text(track.artist).font(.title3).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button { player.toggleLike(track) } label: {
                        Image(systemName: player.isLiked(track) ? "heart.fill" : "heart").font(.title2)
                            .foregroundStyle(player.isLiked(track) ? Theme.accent : .primary)
                            .symbolEffect(.bounce, value: player.isLiked(track))
                            .frame(width: 44, height: 44)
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
                        Image(systemName: player.isPlaying || player.isBuffering ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 72))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    Spacer()
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                }
                .padding(.horizontal, 30)

                HStack {
                    panelButton(.queue, title: "Up next", icon: "list.bullet")
                    panelButton(.lyrics, title: "Lyrics", icon: "quote.bubble")
                    Spacer(minLength: 0)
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
                    .frame(width: 44, height: 44)
                    Button { player.autoplay.toggle() } label: {
                        Image(systemName: "infinity")
                            .foregroundStyle(player.allowsRadio && player.autoplay ? Theme.accent : .secondary)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(!player.allowsRadio)
                    .accessibilityLabel("Autoplay radio")
                    .accessibilityValue(player.allowsRadio && player.autoplay ? "On" : "Off")
                }
                .font(.title3)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .buttonStyle(.plain)
            .onChange(of: track.id) { scrubbing = nil }
            .sheet(item: $playlistPresenter.track) { track in
                AddToPlaylistView(track: track).presentationDetents([.medium, .large])
            }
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

    private func panelButton(_ target: Panel, title: String, icon: String) -> some View {
        Button {
            withAnimation(.spring(duration: 0.3)) { panel = panel == target ? .artwork : target }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                Text(title).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(panel == target ? Color.black : .white)
            .background(.white.opacity(panel == target ? 1 : 0.1), in: RoundedRectangle(cornerRadius: 12))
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
                    .onChange(of: active, initial: true) { _, value in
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
        VStack(spacing: 0) {
            HStack {
                Text("Up next").font(.title2.bold())
                if player.generatingQueue { ProgressView().controlSize(.small) }
                Spacer()
                if !player.upcoming.isEmpty { EditButton() }
            }
            .frame(minHeight: 44)
            List {
                ForEach(Array(player.upcoming.enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track, play: { player.playUpcoming(at: index) }, showMenu: false)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                .onDelete { player.removeFromQueue(at: $0) }
                .onMove { player.moveInQueue(from: $0, to: $1) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if player.upcoming.isEmpty && !player.generatingQueue {
                    Text("Queue is empty").foregroundStyle(.secondary)
                }
            }
        }
    }
}
