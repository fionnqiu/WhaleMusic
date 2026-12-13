import SwiftUI
import WhaleCoreBindings

/// Persistent bottom Liquid Glass capsule bar displaying active track info, live lyric line,
/// transport buttons, and quick expansion into the immersive Now Playing overlay.
struct FloatingPlayerBar: View {
    @Bindable var appState: AppState

    var body: some View {
        WhaleGlassContainer(spacing: 10) {
            HStack(spacing: 14) {
                Button(action: {
                    if appState.currentTrack != nil {
                        appState.showNowPlaying = true
                    }
                }) {
                    HStack(spacing: 12) {
                        TrackArtworkView(
                            urlString: appState.currentTrack?.artworkUrl,
                            size: 42,
                            cornerRadius: 21
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(appState.currentTrack?.title ?? "暂无播放")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)

                                if let source = appState.currentSource {
                                    Text(source.resolvedQualityLabel)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(WhaleTheme.accentSoft, in: Capsule())
                                        .foregroundStyle(WhaleTheme.accentColor)
                                }
                            }

                            Text(subtitleOrLyric)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.whaleContent)

                Spacer(minLength: 8)

                // Compact playback time readout
                if appState.currentTrack != nil {
                    Text("\(WhaleFormat.duration(appState.currentTimeSec)) / \(WhaleFormat.duration(appState.durationSec))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 82, alignment: .trailing)
                }

                // Transport buttons
                HStack(spacing: 12) {
                    Button(action: { appState.playPrevious() }) {
                        Image(systemName: "backward.fill")
                            .font(.subheadline)
                    }
                    .buttonStyle(.whaleContent)
                    .disabled(appState.queue.isEmpty)

                    Button(action: { appState.togglePlayPause() }) {
                        Group {
                            if appState.isLoadingTrack || appState.isBuffering {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: appState.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 32, height: 32)
                        .background(WhaleTheme.accentColor, in: Circle())
                    }
                    .buttonStyle(.whaleContent)
                    .disabled(appState.currentTrack == nil && appState.queue.isEmpty)

                    Button(action: { appState.playNext() }) {
                        Image(systemName: "forward.fill")
                            .font(.subheadline)
                    }
                    .buttonStyle(.whaleContent)
                    .disabled(appState.queue.isEmpty)
                }

                Divider()
                    .frame(height: 22)

                HStack(spacing: 10) {
                    if let track = appState.currentTrack {
                        Button(action: { appState.toggleFavorite(track) }) {
                            Image(systemName: appState.isCurrentTrackFavorite ? "heart.fill" : "heart")
                                .foregroundStyle(appState.isCurrentTrackFavorite ? .pink : .secondary)
                        }
                        .buttonStyle(.whaleContent)
                    }

                    Button(action: { appState.cycleLoopMode() }) {
                        Image(systemName: appState.loopMode.symbolName)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.whaleContent)
                    .help(appState.loopMode.title)

                    Button(action: {
                        appState.showNowPlaying = true
                        appState.showQueueDrawer = true
                    }) {
                        Image(systemName: "list.bullet")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.whaleContent)
                    .help("播放队列 (\(appState.queue.count))")

                    Button(action: { appState.showNowPlaying = true }) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.whaleContent)
                    .help("展开沉浸播放页")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .whaleGlassCapsule(interactive: true)
            .frame(maxWidth: 880)
        }
    }

    private var subtitleOrLyric: String {
        if !appState.activeLyricText.isEmpty {
            return appState.activeLyricText
        }
        guard let track = appState.currentTrack else {
            return "从发现、搜索或曲库中选择一首歌开始播放"
        }
        return track.artist
    }
}
