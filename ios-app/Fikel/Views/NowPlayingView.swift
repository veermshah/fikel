import SwiftUI

struct NowPlayingView: View {
    enum Panel { case artwork, lyrics, queue }

    @Environment(\.dismiss) private var dismiss
    @State private var playlistPresenter = AddToPlaylistPresenter.shared
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var panel: Panel = .artwork
    @State private var scrubbing: Double?
    @State private var artistTrack: Track?
    @State private var tint = Color(white: 0.2)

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
                    case .queue: QueueView { withAnimation(.spring(duration: 0.3)) { panel = .artwork } }
                    }
                }
                .frame(maxHeight: .infinity)

                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title).font(.title2.bold()).lineLimit(1)
                        Button { artistTrack = track } label: {
                            Text(track.artist).font(.title3).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        .accessibilityHint("Opens the artist page")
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
                        Image(systemName: player.isPlaying || player.isBuffering ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.black)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 72, height: 72)
                            .background(.white, in: Circle())
                    }
                    Spacer()
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                }
                .padding(.horizontal, 30)

                HStack {
                    panelButton(.queue, title: "Up next")
                    panelButton(.lyrics, title: "Lyrics")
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
            .contentShape(Rectangle())
            .simultaneousGesture(
                // Lyrics and the queue scroll vertically, so swipes only switch panels from the artwork.
                DragGesture(minimumDistance: 20).onEnded { value in
                    let dy = value.translation.height
                    guard panel == .artwork, abs(dy) > abs(value.translation.width) * 1.3 else { return }
                    if dy < -50 { withAnimation(.spring(duration: 0.3)) { panel = .queue } }
                    else if dy > 90 { dismiss() }
                }
            )
            .onChange(of: track.id) { scrubbing = nil }
            .task(id: track.artworkURL) {
                if let color = await ArtworkTint.color(for: track.artworkURL) {
                    withAnimation(.easeInOut(duration: 0.6)) { tint = color }
                }
            }
            .sheet(item: $artistTrack) { track in
                NavigationStack {
                    TrackArtistView(track: track)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) { Button("Done") { artistTrack = nil } }
                        }
                }
            }
            .sheet(item: $playlistPresenter.track) { track in
                AddToPlaylistView(track: track).presentationDetents([.medium, .large])
            }
            .background {
                LinearGradient(colors: [tint, tint.opacity(0.45), .black], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
        } else {
            ContentUnavailableView {
                Label("Nothing playing", systemImage: "music.note")
            } actions: {
                Button("Close") { dismiss() }
            }
        }
    }

    private func panelButton(_ target: Panel, title: String) -> some View {
        Button {
            withAnimation(.spring(duration: 0.3)) { panel = panel == target ? .artwork : target }
        } label: {
            Text(title.uppercased())
                .font(.system(size: 13, weight: .bold))
                .tracking(0.8)
                .lineLimit(1)
                .foregroundStyle(.white.opacity(panel == target ? 1 : 0.55))
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(alignment: .bottom) {
                    Capsule().fill(.white).frame(width: 28, height: 3).opacity(panel == target ? 1 : 0)
                }
        }
        .accessibilityAddTraits(panel == target ? .isSelected : [])
    }
}

struct LyricsView: View {
    @Environment(APIClient.self) private var api
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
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
            failed = false
            lyrics = downloads.savedLyrics(for: track.id)
            guard lyrics == nil else { return }
            do {
                let fetched = try await api.lyrics(for: track.id)
                lyrics = fetched
                downloads.storeLyrics(fetched, for: track.id)
            } catch {
                failed = true
            }
        }
    }

    private func activeIndex(in lines: [LyricLine]) -> Int {
        let now = player.position + 0.3
        return (lines.lastIndex { $0.time <= now }) ?? 0
    }
}

struct QueueView: View {
    @Environment(PlayerService.self) private var player
    @State private var editMode: EditMode = .inactive
    var close: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Up next").font(.title2.bold())
                    Text("Hold and drag to reorder, swipe to remove").font(.caption).foregroundStyle(.white.opacity(0.6))
                }
                if player.generatingQueue { ProgressView().controlSize(.small) }
                Spacer()
                if !player.upcoming.isEmpty {
                    Button(editMode.isEditing ? "Done" : "Edit") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                    .font(.subheadline.bold())
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24).onEnded { if $0.translation.height > 60 { close() } })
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
            .environment(\.editMode, $editMode)
            .onChange(of: player.upcoming.isEmpty) { if $1 { editMode = .inactive } }
            .overlay {
                if player.upcoming.isEmpty && !player.generatingQueue {
                    Text("Queue is empty").foregroundStyle(.secondary)
                }
            }
        }
    }
}
