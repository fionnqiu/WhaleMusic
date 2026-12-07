import SwiftUI
import WhaleCoreBindings

/// Reusable track list row shared across Discover, Search, and Library screens so
/// play, favorite, download, queue, and playlist actions stay consistent.
struct TrackRowView: View {
    let track: FfiTrack
    let index: Int?
    let appState: AppState
    let onPlay: () -> Void

    @State private var isHovered = false

    private var isCurrent: Bool {
        appState.currentTrack?.uid == track.uid
    }

    private var isFavorite: Bool {
        appState.favoriteIds.contains(track.uid)
    }

    var body: some View {
        HStack(spacing: 12) {
            if let index {
                Text(isCurrent && appState.isPlaying ? "♪" : "\(index + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .frame(width: 24, alignment: .trailing)
            }

            TrackArtworkView(urlString: track.artworkUrl, size: 42, cornerRadius: WhaleRadius.artworkSmall)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(1)

                    Text(track.pluginId)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }

                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isHovered || isCurrent {
                HStack(spacing: 6) {
                    Button(action: onPlay) {
                        Image(systemName: isCurrent && appState.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .help("播放")

                    Button(action: { appState.enqueueNext(track) }) {
                        Image(systemName: "text.insert")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .help("下一首播放")

                    Button(action: { appState.enqueueDownload(tracks: [track]) }) {
                        Image(systemName: "arrow.down.circle")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .help("下载")
                }
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }

            Button(action: { appState.toggleFavorite(track) }) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? .pink : .secondary)
            }
            .buttonStyle(.plain)

            Text(WhaleFormat.duration(track.durationSec))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)

            Menu {
                Button("立即播放", action: onPlay)
                Button("下一首播放") { appState.enqueueNext(track) }
                Button(isFavorite ? "取消喜欢" : "添加到我喜欢") { appState.toggleFavorite(track) }
                Divider()
                Menu("下载音质") {
                    ForEach(FfiAudioQuality.allCases) { quality in
                        Button(quality.displayName) {
                            appState.enqueueDownload(tracks: [track], quality: quality)
                        }
                    }
                }
                if !appState.playlists.isEmpty {
                    Menu("添加到歌单") {
                        ForEach(appState.playlists) { playlist in
                            Button(playlist.name) {
                                appState.addTracks([track], toPlaylist: playlist)
                            }
                        }
                    }
                }
                Divider()
                Button("手动换源搜索") {
                    appState.playTrack(track)
                    appState.showNowPlaying = true
                    appState.showManualSwitchSheet = true
                    Task { await appState.searchAlternativeSources(for: track) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: WhaleRadius.innerControl, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(0.12) : (isHovered ? Color.primary.opacity(0.05) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: onPlay)
    }

    private var subtitleText: String {
        if let album = track.album, !album.isEmpty {
            return "\(track.artist) · \(album)"
        }
        return track.artist
    }
}
