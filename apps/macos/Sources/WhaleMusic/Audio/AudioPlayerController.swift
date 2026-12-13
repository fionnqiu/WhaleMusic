import AppKit
import AVFoundation
import Foundation
import MediaPlayer
@preconcurrency import WhaleCoreBindings

/// Bridges `FfiPlayableSource` playback to `AVPlayer`, system media controls (`MPRemoteCommandCenter`),
/// Now Playing metadata (`MPNowPlayingInfoCenter`), and 100 ms lyric/progress synchronization.
@MainActor
final class AudioPlayerController {
    private let player = AVPlayer()
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var failedEndObserver: NSObjectProtocol?
    private var stalledObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var loadedRangesObservation: NSKeyValueObservation?
    private var artworkFetchTask: Task<Void, Never>?
    private var cachedArtworkURL: String?
    private var cachedArtwork: MPMediaItemArtwork?
    /// Target resume timestamp when switching quality tiers mid-track.
    private var pendingSeekSeconds: Double?
    // 播放条目与跳转分别校验，防止已经入队的进度回调污染下一条目。
    private var durationObservation: NSKeyValueObservation?
    private var verifiedDuration: Double?
    private var seekGeneration = 0
    private var isSeeking = false
    private var prepared = false
    private var outputMonitor: AudioOutputMonitor?
    private var sleepObservers: [NSObjectProtocol] = []
    private let publishSystemInfo: Bool
    private var isStalledBuffering = false

    weak var appState: AppState?

    /// 底层 AVPlayer 当前是否真实处于出声播放状态（非缓冲等待、非暂停/无条目）。
    var isActivelyPlaying: Bool {
        player.currentItem != nil
            && player.currentItem?.status != .failed
            && player.timeControlStatus == .playing
            && !isStalledBuffering
    }

    /// 当前条目是否可直接恢复播放（否则上层应重新解析载入当前曲目，防止无声空转）。
    var canResumeDirectly: Bool {
        guard let item = player.currentItem else { return false }
        return item.status != .failed
    }

    var volume: Float = 0.85 {
        didSet {
            player.volume = volume
        }
    }

    init(publishSystemInfo: Bool = true) {
        self.publishSystemInfo = publishSystemInfo
        player.volume = volume
        if publishSystemInfo {
            setupRemoteCommands()
            outputMonitor = AudioOutputMonitor { [weak self] in
                self?.appState?.pauseForOutputChange()
            }
            let workspace = NSWorkspace.shared.notificationCenter
            sleepObservers = [
                workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.appState?.handleSystemSleep() }
                },
                workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.outputMonitor?.refresh()
                        self?.appState?.handleSystemWake()
                    }
                }
            ]
        }
    }

    deinit {
        for observer in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failedEndObserver {
            NotificationCenter.default.removeObserver(failedEndObserver)
        }
        if let stalledObserver {
            NotificationCenter.default.removeObserver(stalledObserver)
        }
        statusObservation?.invalidate()
        timeControlObservation?.invalidate()
        loadedRangesObservation?.invalidate()
        artworkFetchTask?.cancel()
    }

    func play(source: FfiPlayableSource, track: FfiTrack, startAtSeconds: Double = 0) {
        cleanupCurrentItemObservers()
        pendingSeekSeconds = startAtSeconds > 0 ? startAtSeconds : nil
        verifiedDuration = nil
        prepared = false
        isStalledBuffering = false

        let asset: AVURLAsset
        if source.isLocal {
            // 统一规范化 file:// 与纯绝对路径，避免 check_local_source 返回 file:// URI 被拼接成非法路径
            let fileURL: URL
            let rawPath = source.uri.hasPrefix("file://") ? String(source.uri.dropFirst(7)) : source.uri
            // 内核老版本返回未转义的本地路径，歌曲名里可能有 #、% 或问号。
            if FileManager.default.fileExists(atPath: rawPath) {
                fileURL = URL(fileURLWithPath: rawPath)
            } else if let parsed = URL(string: source.uri), parsed.isFileURL {
                fileURL = parsed
            } else {
                fileURL = URL(fileURLWithPath: rawPath)
            }
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                appState?.handleAudioPlaybackFailure("本地音频文件不存在：\(fileURL.lastPathComponent)")
                return
            }
            asset = AVURLAsset(url: fileURL)
        } else if let remoteURL = URL(string: source.uri) {
            // Forward plugin-provided Referer / User-Agent / Cookie headers directly to AVFoundation.
            let options: [String: Any] = source.headers.isEmpty
                ? [:]
                : ["AVURLAssetHTTPHeaderFieldsKey": source.headers]
            asset = AVURLAsset(url: remoteURL, options: options)
        } else {
            appState?.handleAudioPlaybackFailure("无效音频地址：\(source.uri)")
            return
        }

        let item = AVPlayerItem(asset: asset)
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                switch observedItem.status {
                case .readyToPlay:
                    guard !self.prepared, self.checkDuration(of: observedItem) else { return }
                    self.prepared = true
                    if let target = self.pendingSeekSeconds {
                        self.pendingSeekSeconds = nil
                        self.seek(toSeconds: target)
                    } else if self.appState?.wantsPlayback == true {
                        self.player.play()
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

        // 部分流在 readyToPlay 时仍没有时长，稍后收到有限值时再核对。
        durationObservation = item.observe(\.duration, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                if self.checkDuration(of: observedItem) { self.syncNowPlayingState() }
            }
        }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item, let state = self.appState else { return }
                switch observedPlayer.timeControlStatus {
                case .playing:
                    guard state.wantsPlayback else {
                        self.player.pause()
                        return
                    }
                    self.isStalledBuffering = false
                    guard !self.isSeeking, self.checkDuration(of: item) else { return }
                    state.handlePlaybackStarted()
                case .waitingToPlayAtSpecifiedRate:
                    self.isStalledBuffering = true
                    state.handleBufferingStateChanged(stalled: true, cachedDurationSec: nil)
                case .paused:
                    self.isStalledBuffering = false
                    // 曲终前也会先进入 paused，保留结束通知处理队列的机会。
                    if !self.isSeeking && state.isPlaying { state.handlePlayerPaused() }
                    self.updateNowPlayingPlaybackState()
                @unknown default:
                    break
                }
            }
        }

        // 监听远端流有效缓冲区间增长，通知看门狗在无损大文件持续进流时平滑延展超时上限
        loadedRangesObservation = item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observedItem else { return }
                guard self.isStalledBuffering else { return }
                let position = observedItem.currentTime()
                guard let range = observedItem.loadedTimeRanges.map(\.timeRangeValue).first(where: {
                    CMTimeRangeContainsTime($0, time: position)
                }) else { return }
                let loadedEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(range))
                if loadedEnd.isFinite && loadedEnd > 0 {
                    self.appState?.handleBufferingStateChanged(stalled: self.isStalledBuffering, cachedDurationSec: loadedEnd)
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.appState?.handleTrackEnded()
            }
        }

        // 监听播放中途因网络断开导致未能播到末尾的事件（无损流尾断连交由上层做流尾自然播完容错或自动换源）
        failedEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let errDesc = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?
                .localizedDescription ?? "音频流传输中断"
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.appState?.handleAudioPlaybackFailure(errDesc)
            }
        }

        stalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.isStalledBuffering = true
                self.appState?.handleBufferingStateChanged(stalled: true, cachedDurationSec: nil)
            }
        }

        player.replaceCurrentItem(with: item)
        setupTimeObserver(for: item)
        updateNowPlayingInfo(track: track)
        if publishSystemInfo { fetchArtworkIfNeeded(for: track) }
    }

    /// Stops the pipeline before a new resolve starts so the old stream can't keep playing
    /// over a track the user already switched away from.
    func prepareReset() {
        prepared = false
        isStalledBuffering = false
        isSeeking = false
        pendingSeekSeconds = nil
        seekGeneration += 1
        artworkFetchTask?.cancel()
        cleanupCurrentItemObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    func pause() {
        isStalledBuffering = false
        player.pause()
        updateNowPlayingPlaybackState()
    }

    /// 尚未就绪或正在跳转时由对应的完成回调读取最新播放意图。
    @discardableResult
    func resume() -> Bool {
        guard canResumeDirectly else { return false }
        if prepared && !isSeeking { player.play() }
        updateNowPlayingPlaybackState()
        return true
    }

    func seek(toSeconds seconds: Double) {
        guard let item = player.currentItem else { return }
        guard prepared else {
            pendingSeekSeconds = seconds
            return
        }
        seekGeneration += 1
        let generation = seekGeneration
        isSeeking = true
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item, self.seekGeneration == generation else { return }
                self.isSeeking = false
                if self.appState?.wantsPlayback == true {
                    self.player.play()
                    if self.isActivelyPlaying { self.appState?.handlePlaybackStarted() }
                }
                self.updateNowPlayingPlaybackState()
            }
        }
    }

    func stop() {
        prepareReset()
        guard publishSystemInfo else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// 同一条目只对有效时长的实质变化重新计分，拒绝后立即停止使用该条目。
    private func checkDuration(of item: AVPlayerItem) -> Bool {
        let seconds = item.duration.seconds
        guard seconds.isFinite, seconds > 0 else { return true }
        if let verifiedDuration, abs(seconds - verifiedDuration) < 1 { return true }
        verifiedDuration = seconds
        return appState?.updateDurationFromPlayer(seconds, verifySource: true) ?? true
    }

    private func setupTimeObserver(for item: AVPlayerItem) {
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item, self.prepared,
                      !self.isSeeking, let state = self.appState else { return }
                // 从当前条目重读，丢弃跳转前已排入队列的时间样本。
                let seconds = item.currentTime().seconds
                guard seconds.isFinite, self.checkDuration(of: item) else { return }
                state.updatePlaybackProgress(currentTimeSec: seconds, durationSec: nil)
                self.updateNowPlayingElapsed(seconds, duration: state.durationSec)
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

        // Advertise the 4 loop modes so the system media controls can switch them directly.
        // `MPRemoteCommand` exposes no "supported modes" list on macOS; enabling the commands
        // plus keeping `currentRepeatType`/`currentShuffleType` in sync is what the system reads.
        commandCenter.changeRepeatModeCommand.isEnabled = true
        commandCenter.changeRepeatModeCommand.addTarget { [weak self] event in
            guard let repeatEvent = event as? MPChangeRepeatModeCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                guard let appState = self?.appState else { return }
                switch repeatEvent.repeatType {
                case .one:
                    appState.setLoopMode(.single)
                case .all:
                    // 系统发送目标值，重复的命令应保持相同模式。
                    appState.setLoopMode(.list)
                case .off:
                    appState.setLoopMode(.sequence)
                @unknown default:
                    break
                }
            }
            return .success
        }

        commandCenter.changeShuffleModeCommand.isEnabled = true
        commandCenter.changeShuffleModeCommand.addTarget { [weak self] event in
            guard let shuffleEvent = event as? MPChangeShuffleModeCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                guard let appState = self?.appState else { return }
                if shuffleEvent.shuffleType != .off {
                    appState.setLoopMode(.shuffle)
                } else if appState.loopMode == .shuffle {
                    appState.setLoopMode(.list)
                }
            }
            return .success
        }

        // The Now Playing panel has a dedicated "like" affordance on macOS.
        commandCenter.likeCommand.isEnabled = true
        commandCenter.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let appState = self?.appState, let track = appState.currentTrack else { return }
                appState.toggleFavorite(track)
            }
            return .success
        }
    }

    /// Pushes the current loop mode into the system controls so the UI reflects app state.
    func syncLoopMode(_ mode: LoopMode) {
        guard publishSystemInfo else { return }
        let commandCenter = MPRemoteCommandCenter.shared()
        switch mode {
        case .single:
            commandCenter.changeRepeatModeCommand.currentRepeatType = .one
            commandCenter.changeShuffleModeCommand.currentShuffleType = .off
        case .list:
            commandCenter.changeRepeatModeCommand.currentRepeatType = .all
            commandCenter.changeShuffleModeCommand.currentShuffleType = .off
        case .sequence:
            commandCenter.changeRepeatModeCommand.currentRepeatType = .off
            commandCenter.changeShuffleModeCommand.currentShuffleType = .off
        case .shuffle:
            commandCenter.changeRepeatModeCommand.currentRepeatType = .off
            commandCenter.changeShuffleModeCommand.currentShuffleType = .items
        }
        syncNowPlayingState()
    }

    /// Re-publishes Now Playing metadata from the current `AppState` snapshot.
    func syncNowPlayingState() {
        guard let appState, let track = appState.currentTrack else { return }
        updateNowPlayingInfo(track: track)
    }

    private func cleanupCurrentItemObservers() {
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        durationObservation?.invalidate()
        durationObservation = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        loadedRangesObservation?.invalidate()
        loadedRangesObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedEndObserver {
            NotificationCenter.default.removeObserver(failedEndObserver)
            self.failedEndObserver = nil
        }
        if let stalledObserver {
            NotificationCenter.default.removeObserver(stalledObserver)
            self.stalledObserver = nil
        }
    }

    private func updateNowPlayingInfo(track: FfiTrack) {
        guard publishSystemInfo, appState?.currentTrack?.uid == track.uid else { return }
        // 严格以底层真实出声状态驱动系统媒体中心速率，杜绝缓冲或报错无声时进度条空跑
        let activelyPlaying = (appState?.isPlaying ?? false) && !(appState?.isBuffering ?? false) && isActivelyPlaying
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: appState?.currentTimeSec ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: activelyPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false
        ]
        if let album = track.album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        let duration = appState?.durationSec ?? track.durationSec ?? 0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        // The active lyric line rides along so third-party Now Playing widgets can show lyrics.
        if let appState, !appState.activeLyricText.isEmpty {
            info[MPMediaItemPropertyLyrics] = appState.activeLyricText
        }
        if cachedArtworkURL == track.artworkUrl, let cachedArtwork {
            info[MPMediaItemPropertyArtwork] = cachedArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = activelyPlaying ? .playing : .paused
    }

    private func updateNowPlayingPlaybackState() {
        guard let appState, let track = appState.currentTrack else { return }
        updateNowPlayingInfo(track: track)
    }

    private func updateNowPlayingElapsed(_ elapsed: Double, duration: Double) {
        guard publishSystemInfo, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        let activelyPlaying = (appState?.isPlaying ?? false) && !(appState?.isBuffering ?? false) && isActivelyPlaying
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = activelyPlaying ? 1.0 : 0.0
        if let appState {
            // Keep the lyric field in step with playback without rebuilding the whole dictionary.
            let line = appState.activeLyricText
            info[MPMediaItemPropertyLyrics] = line.isEmpty ? nil : line
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = activelyPlaying ? .playing : .paused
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
