import AppKit
import AVFoundation
import Foundation
import MediaPlayer
@preconcurrency import WhaleCoreBindings

/// Bridges `FfiPlayableSource` playback to `AVPlayer`, system media controls (`MPRemoteCommandCenter`),
/// Now Playing metadata (`MPNowPlayingInfoCenter`), and 100ms lyric/progress synchronization.
@MainActor
final class AudioPlayerController {
    private let player = AVPlayer()
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var artworkFetchTask: Task<Void, Never>?
    private var cachedArtworkURL: String?
    private var cachedArtwork: MPMediaItemArtwork?
    // Records target resume timestamp when switching quality tiers mid-track.
    private var pendingSeekSeconds: Double?

    weak var appState: AppState?

    var volume: Float = 0.85 {
        didSet {
            player.volume = volume
        }
    }

    init() {
        player.volume = volume
        setupTimeObserver()
        setupRemoteCommands()
    }

    deinit {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        statusObservation?.invalidate()
        artworkFetchTask?.cancel()
    }

    func play(source: FfiPlayableSource, track: FfiTrack, startAtSeconds: Double = 0) {
        cleanupCurrentItemObservers()
        pendingSeekSeconds = startAtSeconds > 1.0 ? startAtSeconds : nil

        let asset: AVURLAsset
        if source.isLocal {
            let fileURL = URL(fileURLWithPath: source.uri)
            asset = AVURLAsset(url: fileURL)
        } else if let remoteURL = URL(string: source.uri) {
            // Forward plugin-provided Referer / User-Agent / Cookie headers directly to AVFoundation.
            let options: [String: Any] = source.headers.isEmpty
                ? [:]
                : ["AVURLAssetHTTPHeaderFieldsKey": source.headers]
            asset = AVURLAsset(url: remoteURL, options: options)
        } else {
            appState?.handleAudioPlaybackFailure("无效音频地址: \(source.uri)")
            return
        }

        let item = AVPlayerItem(asset: asset)
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    let duration = observedItem.duration.seconds
                    if duration.isFinite && duration > 0 {
                        self.appState?.updateDurationFromPlayer(duration)
                    }
                    if let seekTarget = self.pendingSeekSeconds {
                        self.pendingSeekSeconds = nil
                        self.seek(toSeconds: seekTarget)
                    }
                    self.updateNowPlayingInfo(track: track)
                case .failed:
                    let message = observedItem.error?.localizedDescription ?? "音频加载失败"
                    self.appState?.handleAudioPlaybackFailure(message)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState?.handleTrackEnded()
            }
        }

        player.replaceCurrentItem(with: item)
        player.play()
        updateNowPlayingInfo(track: track)
        fetchArtworkIfNeeded(for: track)
    }

    func pause() {
        player.pause()
        updateNowPlayingPlaybackState()
    }

    func resume() {
        player.play()
        updateNowPlayingPlaybackState()
    }

    func seek(toSeconds seconds: Double) {
        let clamped = max(0, seconds)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateNowPlayingPlaybackState()
            }
        }
    }

    func stop() {
        pendingSeekSeconds = nil
        cleanupCurrentItemObservers()
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func setupTimeObserver() {
        // 100ms cadence keeps lyric highlight transitions and scrubbers responsive without excess overhead.
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, let appState = self.appState else { return }
                let sec = time.seconds
                guard sec.isFinite else { return }
                let itemDuration = self.player.currentItem?.duration.seconds
                let validDuration = (itemDuration?.isFinite == true && (itemDuration ?? 0) > 0) ? itemDuration : nil
                appState.updatePlaybackProgress(currentTimeSec: sec, durationSec: validDuration)
                self.updateNowPlayingElapsed(sec, duration: validDuration ?? appState.durationSec)
            }
        }
    }

    private func setupRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState?.resumePlayback()
            }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState?.pausePlayback()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState?.togglePlayPause()
            }
            return .success
        }

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState?.playNext()
            }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appState?.playPrevious()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.appState?.seek(to: positionEvent.positionTime)
            }
            return .success
        }
    }

    private func cleanupCurrentItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func updateNowPlayingInfo(track: FfiTrack) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: appState?.currentTimeSec ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: (appState?.isPlaying ?? false) ? 1.0 : 0.0
        ]
        if let album = track.album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        let duration = appState?.durationSec ?? track.durationSec ?? 0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if cachedArtworkURL == track.artworkUrl, let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = (appState?.isPlaying ?? false) ? .playing : .paused
    }

    private func updateNowPlayingPlaybackState() {
        guard let appState, let track = appState.currentTrack else { return }
        updateNowPlayingInfo(track: track)
    }

    private func updateNowPlayingElapsed(_ elapsed: Double, duration: Double) {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = (appState?.isPlaying ?? false) ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func fetchArtworkIfNeeded(for track: FfiTrack) {
        artworkFetchTask?.cancel()
        guard let artworkUrl = track.artworkUrl, !artworkUrl.isEmpty, let url = URL(string: artworkUrl) else {
            cachedArtworkURL = nil
            cachedArtwork = nil
            return
        }
        if cachedArtworkURL == artworkUrl, cachedArtwork != nil { return }

        artworkFetchTask = Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled, let nsImage = NSImage(data: data) else { return }
                let artwork = MPMediaItemArtwork(boundsSize: nsImage.size) { _ in nsImage }
                self.cachedArtworkURL = artworkUrl
                self.cachedArtwork = artwork
                if self.appState?.currentTrack?.uid == track.uid {
                    self.updateNowPlayingInfo(track: track)
                }
            } catch {
                // Ignore transient artwork fetch errors so audio playback stays unaffected.
            }
        }
    }
}
