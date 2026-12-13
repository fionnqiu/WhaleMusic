import SwiftUI
import WhaleCoreBindings

/// Reusable track list row shared across Discover, Search, Library, and detail pages so play,
/// favorite, download, queue, playlist, and multi-select behavior stay consistent.
struct TrackRowView: View {
    let track: FfiTrack
    let index: Int?
    let appState: AppState
    let onPlay: () -> Void

    /// Multi-select wiring. When `selectionMode` is true the row shows a checkbox and its
    /// primary tap toggles selection instead of playing.
    var selectionMode: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: (() -> Void)?

    /// Extra row actions supplied by the hosting page (e.g. "从歌单移除" for self-created playlists).
    var extraMenuItems: AnyView?

    @State private var isHovered = false

    private var isCurrent: Bool {
        appState.currentTrack?.uid == track.uid
    }

    private var isFavorite: Bool {
        appState.favoriteIds.contains(track.uid)
    }

    var body: some View {
        HStack(spacing: 12) {
            if selectionMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? WhaleTheme.accentColor : .secondary)
                    .frame(width: 22)
                    .contentTransition(.symbolEffect(.replace))
            } else if let index {
                Text(isCurrent && appState.isPlaying ? "♪" : "\(index + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                    .frame(width: 24, alignment: .trailing)
            }

            TrackArtworkView(urlString: track.artworkUrl, size: 42, cornerRadius: WhaleRadius.artworkSmall)

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)

                // Source is folded into the subtitle so a long source name never squeezes the title.
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if !selectionMode, isHovered || isCurrent {
                HStack(spacing: 6) {
                    Button {
                        // 当前曲目只切换播放状态，避免重建队列并丢失进度。
                        if isCurrent {
                            appState.togglePlayPause()
                        } else {
                            onPlay()
                        }
                    } label: {
                        Image(systemName: isCurrent && appState.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.whaleTool)
                    .help(isCurrent && appState.isPlaying ? "暂停" : "播放")

                    Button(action: { appState.enqueueNext(track) }) {
                        Image(systemName: "text.insert")
                            .font(.subheadline)
                    }
                    .buttonStyle(.whaleTool)
                    .help("下一首播放")

                    Button(action: { appState.enqueueDownload(tracks: [track]) }) {
                        Image(systemName: "arrow.down.circle")
                            .font(.subheadline)
                    }
                    .buttonStyle(.whaleTool)
                    .help("下载")
                }
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }

            if !selectionMode {
                Button(action: { appState.toggleFavorite(track) }) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(isFavorite ? .pink : .secondary)
                }
                .buttonStyle(.whaleTool)
                .help(isFavorite ? "取消喜欢" : "添加到我喜欢")
            }

            Text(WhaleFormat.duration(track.durationSec))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)

            if !selectionMode {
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
                    if !appState.customPlaylists.isEmpty {
                        Menu("添加到歌单") {
                            ForEach(appState.customPlaylists) { playlist in
                                Button(playlist.name) {
                                    appState.addTracks([track], toPlaylist: playlist)
                                }
                            }
                        }
                    }
                    if let extraMenuItems {
                        Divider()
                        extraMenuItems
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: WhaleRadius.innerControl, style: .continuous)
                .fill(rowBackground)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        // 仅在多选模式挂载单击勾选，普通浏览模式仅挂载双击播放，避免单击识别器吞掉双击手势
        .modifier(TrackRowClickModifier(
            selectionMode: selectionMode,
            onSingleTapSelect: { onToggleSelect?() },
            onDoubleTapPlay: onPlay
        ))
        // 仅由实现了选择逻辑的列表提供多选入口。
        .contextMenu {
            if !selectionMode {
                if let onToggleSelect {
                    Button("多选", action: onToggleSelect)
                }
                Button("立即播放", action: onPlay)
                Button("下一首播放") { appState.enqueueNext(track) }
            }
        }
    }

    private var rowBackground: Color {
        if selectionMode && isSelected {
            // Soft brand tint without a hard border, matching the HarmonyOS selection styling.
            return WhaleTheme.accentColor.opacity(0.14)
        }
        if isCurrent {
            return Color.accentColor.opacity(0.12)
        }
        return isHovered ? Color.primary.opacity(0.05) : .clear
    }

    private var subtitleText: String {
        let source = appState.pluginName(for: track.pluginId)
        if let album = track.album, !album.isEmpty {
            return "\(source) · \(track.artist) · \(album)"
        }
        return "\(source) · \(track.artist)"
    }
}

private struct TrackRowClickModifier: ViewModifier {
    let selectionMode: Bool
    let onSingleTapSelect: () -> Void
    let onDoubleTapPlay: () -> Void

    func body(content: Content) -> some View {
        if selectionMode {
            content.onTapGesture {
                onSingleTapSelect()
            }
        } else {
            content.onTapGesture(count: 2) {
                onDoubleTapPlay()
            }
        }
    }
}

/// Compact platform badge used by the account card, source hub, and search sort menu.
struct PlatformBadgeView: View {
    let platformId: String
    var size: CGFloat = 20

    var body: some View {
        let tint = PlatformIdentity.tint(platformId)
        Text(PlatformIdentity.badgeCharacter(platformId))
            .font(.system(size: max(9, size * 0.55), weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityLabel(PlatformIdentity.displayName(platformId))
    }
}
