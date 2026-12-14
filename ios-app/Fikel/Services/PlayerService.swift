import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// AVQueuePlayer-backed playback with a one-track lookahead, infinite radio, telemetry,
/// background audio, and Lock Screen / Control Center integration.
@MainActor
@Observable
final class PlayerService {
    private(set) var current: Track?
    private(set) var upcoming: [Track] = []
    private(set) var history: [Track] = []
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    var autoplay = true
    var exploration: Double = UserDefaults.standard.object(forKey: "exploration") as? Double ?? 0.35 {
        didSet { UserDefaults.standard.set(exploration, forKey: "exploration") }
    }

    var lastError: String?
    var likedIds: Set<String> = []

    private let api: APIClient
    private let telemetry: TelemetryService
    private let downloads: DownloadManager
    private let player = AVQueuePlayer()
    private var itemTracks: [ObjectIdentifier: Track] = [:]
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var radioSeed: String?
    private var queueID = UUID()
    private var fetchingRadio: UUID?
    var allowsRadio: Bool { radioSeed != nil }
    private var artworkTask: Task<Void, Never>?
    private var artwork: MPMediaItemArtwork?

    init(api: APIClient, telemetry: TelemetryService, downloads: DownloadManager) {
        self.api = api
        self.telemetry = telemetry
        self.downloads = downloads
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
    }

    // MARK: Queue control

    func play(_ tracks: [Track], startAt index: Int = 0, radio: Bool = true) {
        guard tracks.indices.contains(index) else { return }
        reportSkipIfNeeded()
        queueID = UUID()
        if !radio || !allowsRadio { history.removeAll() }
        else if let current { history.append(current) }
        current = tracks[index]
        upcoming = Array(tracks[(index + 1)...])
        radioSeed = radio ? tracks[index].id : nil
        rebuildPlayerQueue()
        player.play()
        didStart()
    }

    func startRadio(from track: Track) {
        play([track], radio: true)
        Task { await extendRadio(force: true) }
    }

    func playNext(_ track: Track) {
        upcoming.insert(track, at: 0)
        syncLookahead()
    }

    func addToQueue(_ track: Track) {
        upcoming.append(track)
        syncLookahead()
    }

    func removeFromQueue(at offsets: IndexSet) {
        upcoming.remove(atOffsets: offsets)
        syncLookahead()
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        upcoming.move(fromOffsets: source, toOffset: destination)
        syncLookahead()
    }

    func togglePlayPause() {
        if isPlaying { player.pause() } else { player.play() }
    }

    func next() {
        guard !upcoming.isEmpty else {
            guard allowsRadio else { return }
            let id = queueID
            Task {
                await extendRadio(force: true)
                if id == queueID, !upcoming.isEmpty { next() }
            }
            return
        }
        reportSkipIfNeeded()
        advance()
    }

    func previous() {
        if position > 3 || history.isEmpty {
            seek(to: 0)
            return
        }
        if let current { upcoming.insert(current, at: 0) }
        current = history.removeLast()
        rebuildPlayerQueue()
        player.play()
        didStart()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        position = seconds
        updateNowPlaying()
    }

    func isLiked(_ track: Track) -> Bool { likedIds.contains(track.id) || (track.liked ?? false) && !unlikedIds.contains(track.id) }
    private var unlikedIds: Set<String> = []

    func toggleLike(_ track: Track) {
        let liked = !isLiked(track)
        if liked { likedIds.insert(track.id); unlikedIds.remove(track.id) } else { likedIds.remove(track.id); unlikedIds.insert(track.id) }
        telemetry.record(liked ? "like" : "unlike", track: track)
        MPRemoteCommandCenter.shared().likeCommand.isActive = liked
    }

    // MARK: Internals

    private func playerItem(for track: Track) -> AVPlayerItem? {
        let url: URL
        if let local = downloads.localURL(for: track.id) {
            url = local
        } else if let remote = try? api.streamURL(for: track.id) {
            url = remote
        } else {
            return nil
        }
        var options: [String: Any] = [:]
        if !api.token.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = ["Authorization": "Bearer \(api.token)"] }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        item.preferredForwardBufferDuration = 30
        itemTracks[ObjectIdentifier(item)] = track
        return item
    }

    /// Current item plus the next one, so AVQueuePlayer preloads the upcoming track for gapless transitions.
    private func rebuildPlayerQueue() {
        player.removeAllItems()
        itemTracks.removeAll()
        guard let current, let item = playerItem(for: current) else { return }
        player.insert(item, after: nil)
        syncLookahead()
    }

    private func syncLookahead() {
        let items = player.items()
        for item in items.dropFirst() {
            player.remove(item)
            itemTracks.removeValue(forKey: ObjectIdentifier(item))
        }
        if let next = upcoming.first, let item = playerItem(for: next), let last = player.items().last {
            player.insert(item, after: last)
        }
        if upcoming.count < 3 { Task { await extendRadio() } }
    }

    private func advance() {
        guard !upcoming.isEmpty else { return }
        if let current { history.append(current) }
        current = upcoming.removeFirst()
        if let first = player.items().first, player.items().count > 1, itemTracks[ObjectIdentifier(player.items()[1])]?.id == current?.id {
            player.remove(first)
            itemTracks.removeValue(forKey: ObjectIdentifier(first))
            syncLookahead()
        } else {
            rebuildPlayerQueue()
        }
        player.play()
        didStart()
    }

    private func didStart() {
        guard let current else { return }
        position = 0
        duration = current.duration ?? 0
        telemetry.record("play_start", track: current, duration: current.duration)
        loadArtwork(for: current)
        updateNowPlaying()
        if history.count > 200 { history.removeFirst(history.count - 200) }
    }

    private func reportSkipIfNeeded() {
        guard let current, duration > 0 || position > 0 else { return }
        let total = duration > 0 ? duration : (current.duration ?? 0)
        if total > 0, position / total >= 0.8 {
            telemetry.record("play_complete", track: current, position: position, duration: total)
        } else {
            telemetry.record("skip", track: current, position: position, duration: total > 0 ? total : nil)
        }
    }

    private func itemDidFinish(_ item: AVPlayerItem) {
        guard let track = itemTracks[ObjectIdentifier(item)], track.id == current?.id else { return }
        telemetry.record("play_complete", track: track, position: duration, duration: duration)
        if let current { history.append(current) }
        itemTracks.removeValue(forKey: ObjectIdentifier(item))
        if upcoming.isEmpty {
            current = nil
            isPlaying = false
            guard allowsRadio else {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                return
            }
            let id = queueID
            Task {
                await extendRadio(force: true)
                if id == queueID, current == nil, !upcoming.isEmpty {
                    current = upcoming.removeFirst()
                    rebuildPlayerQueue()
                    player.play()
                    didStart()
                }
            }
            return
        }
        current = upcoming.removeFirst()
        // AVQueuePlayer already advanced to the preloaded item.
        if let playing = player.items().first, itemTracks[ObjectIdentifier(playing)]?.id != current?.id {
            rebuildPlayerQueue()
            player.play()
        } else {
            syncLookahead()
        }
        didStart()
    }

    /// Infinite queue: keep appending radio recommendations seeded from the current track.
    private func extendRadio(force: Bool = false) async {
        let id = queueID
        guard let radioSeed, autoplay, fetchingRadio != id, force || upcoming.count < 3 else { return }
        let seed = current?.id ?? radioSeed
        fetchingRadio = id
        defer { if fetchingRadio == id { fetchingRadio = nil } }
        let exclude = (history.map(\.id) + [seed] + upcoming.map(\.id))
        do {
            let response = try await api.radio(seed: seed, exploration: exploration, exclude: exclude)
            guard id == queueID, autoplay else { return }
            let known = Set(exclude)
            let fresh = response.tracks.filter { !known.contains($0.id) }
            guard !fresh.isEmpty else { return }
            let wasEmpty = upcoming.isEmpty
            upcoming.append(contentsOf: fresh)
            if wasEmpty { syncLookahead() }
        } catch {
            guard id == queueID else { return }
            lastError = "Couldn't extend the queue: \(error.localizedDescription)"
        }
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.position = time.seconds.isFinite ? time.seconds : 0
                if let itemDuration = self.player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
                    if abs(itemDuration - self.duration) > 0.5 {
                        self.duration = itemDuration
                        self.updateNowPlaying()
                    }
                }
            }
        }
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = status == .playing
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        })
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            MainActor.assumeIsolated { self?.itemDidFinish(item) }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            MainActor.assumeIsolated {
                self?.lastError = "Playback failed: \(message ?? "unknown error")"
                self?.next()
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended,
                  let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) else { return }
            MainActor.assumeIsolated { self?.player.play() }
        }
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            lastError = "Audio session error: \(error.localizedDescription)"
        }
    }

    // MARK: Lock Screen / Control Center

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.player.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.player.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: event.positionTime) }
            return .success
        }
        center.likeCommand.localizedTitle = "Like"
        center.likeCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.current else { return }
                self.toggleLike(current)
            }
            return .success
        }
    }

    private func loadArtwork(for track: Track) {
        artwork = nil
        artworkTask?.cancel()
        guard let url = track.artworkURL else { return }
        artworkTask = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data), !Task.isCancelled else { return }
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            updateNowPlaying()
        }
    }

    private func updateNowPlaying() {
        guard let current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let album = current.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
}
