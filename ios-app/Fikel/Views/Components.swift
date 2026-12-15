import SwiftUI

struct ArtworkView: View {
    let url: URL?
    var size: CGFloat? = nil
    var cornerRadius: CGFloat = 8
    var placeholderKey = "fikel"

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Theme.gradient(for: placeholderKey)
                    Image(systemName: "music.note").font(.system(size: (size ?? 120) * 0.35, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: size, height: size)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct TrackRow: View {
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    let track: Track
    var showArtwork = true
    var subtitle: String? = nil
    var play: (() -> Void)?
    var showMenu = true

    var body: some View {
        HStack(spacing: 12) {
            if let play {
                Button(action: play) { details }
                    .buttonStyle(.plain)
            } else {
                details
            }
            if showMenu {
                TrackMenu(track: track) {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .contextMenu { TrackMenuItems(track: track) }
    }

    private var details: some View {
        HStack(spacing: 12) {
            if showArtwork {
                ArtworkView(url: track.artworkURL, size: 52, cornerRadius: 4, placeholderKey: track.id)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(player.current?.id == track.id ? Theme.accent : .white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if downloads.isQueued(track) {
                        Image(systemName: "clock.arrow.circlepath").font(.caption2).foregroundStyle(Theme.accent)
                    } else if downloads.isDownloaded(track) {
                        Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(Theme.accent)
                    }
                    Text(subtitle ?? track.artist).font(.system(size: 14)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if play == nil, let duration = track.duration {
                Text(duration.mmss).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct TrackMenu<Label: View>: View {
    let track: Track
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu { TrackMenuItems(track: track) } label: { label() }
    }
}

struct TrackMenuItems: View {
    @Environment(PlayerService.self) private var player
    @Environment(DownloadManager.self) private var downloads
    @State private var showingPlaylists = false
    let track: Track

    var body: some View {
        Button { player.playNext(track) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(track) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { player.startRadio(from: track) } label: { Label("Start Radio", systemImage: "dot.radiowaves.left.and.right") }
        Button { player.toggleLike(track) } label: {
            player.isLiked(track) ? Label("Unlike", systemImage: "heart.slash") : Label("Like", systemImage: "heart")
        }
        Button { AddToPlaylistPresenter.shared.track = track } label: { Label("Add to Playlist…", systemImage: "music.note.list") }
        if downloads.isDownloaded(track) {
            Button(role: .destructive) { downloads.remove(track) } label: { Label("Remove Download", systemImage: "trash") }
        } else if downloads.isQueued(track) {
            Button { downloads.cancel(track) } label: { Label("Cancel Download", systemImage: "xmark.circle") }
        } else {
            Button { downloads.download(track) } label: { Label("Download", systemImage: "arrow.down.circle") }
        }
    }
}

/// Global presenter so any menu can open the add-to-playlist sheet hosted by RootView.
@MainActor
@Observable
final class AddToPlaylistPresenter {
    static let shared = AddToPlaylistPresenter()
    var track: Track?
}

struct DownloadAllButton: View {
    @Environment(DownloadManager.self) private var downloads
    let tracks: [Track]

    var body: some View {
        let ids = Set(tracks.map(\.id))
        let remaining = ids.subtracting(downloads.downloadedIds)
        let queued = remaining.isSubset(of: Set(downloads.queue.map(\.id)))
        Button { downloads.download(tracks) } label: {
            if remaining.isEmpty {
                Label("Downloaded", systemImage: "checkmark.circle.fill")
            } else if queued {
                ProgressView(value: Double(ids.count - remaining.count), total: Double(ids.count))
                    .progressViewStyle(.circular)
                    .accessibilityLabel("\(remaining.count) downloads remaining")
            } else {
                Label("Download all", systemImage: "arrow.down.circle")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .disabled(queued)
    }
}

struct TrackListView: View {
    @Environment(PlayerService.self) private var player
    let title: String
    var subtitle: String? = nil
    var artworkURL: URL? = nil
    let tracks: [Track]
    var onDelete: ((IndexSet) -> Void)? = nil

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    ArtworkView(url: artworkURL ?? tracks.first?.artworkURL, size: 220, cornerRadius: 16, placeholderKey: title)
                        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    VStack(spacing: 4) {
                        Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    HStack(spacing: 12) {
                        Button { player.play(tracks) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(.black)
                        Button { player.play(tracks.shuffled()) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                        DownloadAllButton(tracks: tracks)
                    }
                    .controlSize(.large)
                    .disabled(tracks.isEmpty)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Section {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    TrackRow(track: track)
                        .onTapGesture { player.play(tracks, startAt: index) }
                }
                .onDelete(perform: onDelete)
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ErrorBanner: View {
    let message: String
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
            Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
            if let retry { Button("Retry", action: retry).buttonStyle(.bordered) }
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

struct LocalSongs: View {
    @Environment(PlayerService.self) private var player
    let tracks: [Track]

    var body: some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            TrackRow(track: track, play: { player.play(tracks, startAt: index, radio: false) })
        }
    }
}
