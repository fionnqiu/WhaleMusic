import SwiftUI
import WhaleCoreBindings

/// Floating multi-select action bar.
///
/// It is a functional-layer control, so it uses Liquid Glass on macOS 26+ and falls back to
/// `.ultraThinMaterial` on older systems — the same discipline the bottom player bar follows.
struct MultiSelectActionBar: View {
    let selectedCount: Int
    let totalCount: Int
    var isFavoritesContext: Bool = false
    var isCustomPlaylist: Bool = false
    var customPlaylists: [FfiPlaylist] = []
    var onExit: () -> Void
    var onToggleSelectAll: () -> Void
    var onFavorite: () -> Void
    var onUnfavorite: () -> Void
    var onAddToQueue: () -> Void
    var onAddToPlaylist: (FfiPlaylist) -> Void
    var onDownload: (FfiAudioQuality) -> Void
    var onRemoveFromPlaylist: () -> Void

    private var isAllSelected: Bool {
        totalCount > 0 && selectedCount >= totalCount
    }

    var body: some View {
        VStack(spacing: 10) {
            // Top status pill: exit, count, select-all.
            HStack(spacing: 10) {
                Button(action: onExit) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.whaleContent)
                .help("退出多选")

                Text(selectedCount > 0 ? "已选 \(selectedCount) 首" : "请选择歌曲")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)

                Button(isAllSelected ? "取消全选" : "全选", action: onToggleSelectAll)
                    .font(.caption.weight(.medium))
                    .buttonStyle(.whaleContent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(WhaleTheme.accentSoft, in: Capsule())
                    .foregroundStyle(WhaleTheme.accentColor)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .whaleGlassCapsule(interactive: true)
            .frame(maxWidth: 420)

            // Bottom action dock.
            HStack(spacing: 14) {
                if isFavoritesContext {
                    actionButton("取消收藏", systemImage: "heart.slash", action: onUnfavorite)
                } else {
                    actionButton("收藏", systemImage: "heart", action: onFavorite)
                }

                actionButton("加队列", systemImage: "text.badge.plus", action: onAddToQueue)

                Menu {
                    if customPlaylists.isEmpty {
                        Text("暂无自定义歌单")
                    } else {
                        ForEach(customPlaylists) { playlist in
                            Button(playlist.name) { onAddToPlaylist(playlist) }
                        }
                    }
                } label: {
                    dockLabel("加歌单", systemImage: "plus.square")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Menu {
                    ForEach(FfiAudioQuality.allCases) { quality in
                        Button(quality.displayName) { onDownload(quality) }
                    }
                } label: {
                    dockLabel("下载", systemImage: "arrow.down.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if isCustomPlaylist {
                    actionButton("移除", systemImage: "trash", role: .destructive, action: onRemoveFromPlaylist)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .whaleGlassCapsule(interactive: true)
        }
        .frame(maxWidth: 640)
    }

    private func actionButton(
        _ title: String,
        systemImage: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            dockLabel(title, systemImage: systemImage)
        }
        // `role: .destructive` already turns the label red through the style, so the dock does
        // not need its own tint override.
        .buttonStyle(.whaleContent)
        .disabled(selectedCount == 0)
    }

    private func dockLabel(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
            Text(title)
                .font(.caption2)
        }
        .frame(minWidth: 48)
    }
}

/// Shared selection state for list pages.
///
/// Owned by the page rather than `AppState` so entering multi-select on one collection never
/// affects another, while all pages get identical enter/exit semantics.
@MainActor
@Observable
final class TrackSelectionModel {
    var isActive = false
    var selectedUids: Set<String> = []

    func enter(with uid: String? = nil) {
        isActive = true
        selectedUids = uid.map { [$0] } ?? []
    }

    func exit() {
        isActive = false
        selectedUids.removeAll()
    }

    func toggle(_ uid: String) {
        if selectedUids.contains(uid) {
            selectedUids.remove(uid)
        } else {
            selectedUids.insert(uid)
        }
    }

    func toggleSelectAll(_ uids: [String]) {
        if selectedUids.count >= uids.count {
            selectedUids.removeAll()
        } else {
            selectedUids = Set(uids)
        }
    }

    func isSelected(_ uid: String) -> Bool {
        selectedUids.contains(uid)
    }

    /// Resolves the selected tracks against the full (unfiltered) list so selections survive filtering.
    func selectedTracks(from tracks: [FfiTrack]) -> [FfiTrack] {
        tracks.filter { selectedUids.contains($0.uid) }
    }
}
