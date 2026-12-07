import SwiftUI
import WhaleCoreBindings

/// Unified music library managing Favorites, Playlists (+ external sheet URL import),
/// Local Music scanning (via Security-Scoped Bookmarks), and Play History, driven by
/// level-2 sidebar navigation under `我的曲库`.
struct LibraryView: View {
    @Bindable var appState: AppState
    let section: SidebarLibrarySection
    @State private var showCreatePlaylistSheet = false
    @State private var newPlaylistName = ""
    @State private var showImportSheetModal = false
    @State private var importPluginId = ""
    @State private var importSheetURL = ""

    enum SidebarLibrarySection: String, CaseIterable, Identifiable {
        case favorites = "喜欢的音乐"
        case playlists = "歌单"
        case local = "本地音乐"
        case history = "最近播放"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(section.rawValue)
                        .font(.title2.bold())
                    Text(sectionSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if section == .playlists {
                    Button("导入外部歌单") {
                        importPluginId = appState.enabledPlugins.first?.id ?? ""
                        showImportSheetModal = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.enabledPlugins.isEmpty)

                    Button("新建歌单") {
                        newPlaylistName = ""
                        showCreatePlaylistSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                } else if section == .local {
                    Button("扫描本地目录") {
                        if let url = BookmarkManager.shared.pickDirectory(
                            title: "选择本地音乐文件夹",
                            prompt: "授权并扫描",
                            persistAsDownloadDir: false
                        ) {
                            appState.scanLocalDirectory(url.path)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 14)

            Divider()

            Group {
                switch section {
                case .favorites:
                    favoritesView
                case .playlists:
                    playlistsView
                case .local:
                    localMusicView
                case .history:
                    historyView
                }
            }
        }
        .sheet(isPresented: $showCreatePlaylistSheet) {
            createPlaylistModal
        }
        .sheet(isPresented: $showImportSheetModal) {
            importExternalSheetModal
        }
    }

    private var sectionSubtitle: String {
        switch section {
        case .favorites:
            return "已收藏 \(appState.favorites.count) 首歌曲"
        case .playlists:
            return "共 \(appState.playlists.count) 个自建或导入歌单"
        case .local:
            return "已索引 \(appState.localTracks.count) 首本地音频"
        case .history:
            return "最近播放记录 \(appState.playHistory.count) 首"
        }
    }

    private var favoritesView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if appState.favorites.isEmpty {
                    ContentUnavailableView("还没有喜欢的歌曲", systemImage: "heart")
                        .padding(40)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                } else {
                    HStack {
                        Text("共 \(appState.favorites.count) 首")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("播放全部") {
                            if let first = appState.favorites.first {
                                appState.playTrack(first, inList: appState.favorites)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("全部下载") {
                            appState.enqueueDownload(tracks: appState.favorites)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    LazyVStack(spacing: 4) {
                        ForEach(Array(appState.favorites.enumerated()), id: \.element.uid) { idx, track in
                            TrackRowView(track: track, index: idx, appState: appState) {
                                appState.playTrack(track, inList: appState.favorites)
                            }
                        }
                    }
                    .padding(12)
                    .whaleGlassCard()
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
    }

    private var playlistsView: some View {
        HStack(spacing: 16) {
            List(appState.playlists, selection: Binding(
                get: { appState.selectedPlaylist?.id },
                set: { id in
                    if let match = appState.playlists.first(where: { $0.id == id }) {
                        appState.selectPlaylist(match)
                    }
                }
            )) { playlist in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.name)
                            .font(.subheadline.weight(.medium))
                        Text("\(playlist.trackCount) 首歌曲")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contextMenu {
                    Button("删除歌单", role: .destructive) {
                        appState.deletePlaylist(playlist)
                    }
                }
                .tag(playlist.id)
            }
            .frame(width: 230)
            .scrollContentBackground(.hidden)
            .whaleGlassCard()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let selected = appState.selectedPlaylist {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(selected.name)
                                    .font(.title3.bold())
                                if let src = selected.sourceUrl {
                                    Text(src)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button("播放全部") {
                                if let first = appState.selectedPlaylistTracks.first {
                                    appState.playTrack(first, inList: appState.selectedPlaylistTracks)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(appState.selectedPlaylistTracks.isEmpty)

                            Button("全部下载") {
                                appState.enqueueDownload(tracks: appState.selectedPlaylistTracks)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(appState.selectedPlaylistTracks.isEmpty)

                            Button("删除", role: .destructive) {
                                appState.deletePlaylist(selected)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if appState.selectedPlaylistTracks.isEmpty {
                            ContentUnavailableView("歌单内暂无歌曲", systemImage: "music.note")
                                .padding(32)
                                .frame(maxWidth: .infinity)
                        } else {
                            LazyVStack(spacing: 4) {
                                ForEach(Array(appState.selectedPlaylistTracks.enumerated()), id: \.element.uid) { idx, track in
                                    TrackRowView(track: track, index: idx, appState: appState) {
                                        appState.playTrack(track, inList: appState.selectedPlaylistTracks)
                                    }
                                }
                            }
                        }
                    } else {
                        ContentUnavailableView("选择或创建一个歌单", systemImage: "music.note.list")
                            .padding(40)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
                .whaleGlassCard()
                .padding(.bottom, 86)
            }
        }
        .padding(24)
    }

    private var localMusicView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let progress = appState.scanProgressText {
                    HStack(spacing: 8) {
                        if appState.isScanningLocal {
                            ProgressView().controlSize(.small)
                        }
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
                }

                if appState.localTracks.isEmpty {
                    ContentUnavailableView(
                        "尚未索引本地音乐",
                        systemImage: "folder.badge.plus",
                        description: Text("点击右上角「扫描本地目录」，授权后将自动读取 MP3 / FLAC / M4A / WAV / OGG 元数据。")
                    )
                    .padding(36)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    let mappedTracks = appState.localTracks.map { $0.asFfiTrack() }
                    HStack {
                        Text("已索引 \(appState.localTracks.count) 首本地歌曲")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("播放全部") {
                            if let first = mappedTracks.first {
                                appState.playTrack(first, inList: mappedTracks)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    LazyVStack(spacing: 4) {
                        ForEach(Array(appState.localTracks.enumerated()), id: \.element.id) { idx, local in
                            let ffiTrack = local.asFfiTrack()
                            HStack(spacing: 12) {
                                Text("\(idx + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, alignment: .trailing)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(local.title)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text("\(local.artist)\(local.album.map { " · \($0)" } ?? "") · \(local.format.uppercased()) · \(WhaleFormat.bytes(local.fileSize))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(WhaleFormat.duration(local.durationSec))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button("播放") {
                                    appState.playTrack(ffiTrack, inList: mappedTracks)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(12)
                    .whaleGlassCard()
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
    }

    private var historyView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if appState.playHistory.isEmpty {
                    ContentUnavailableView("暂无播放记录", systemImage: "clock")
                        .padding(40)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(appState.playHistory.enumerated()), id: \.element.uid) { idx, track in
                            TrackRowView(track: track, index: idx, appState: appState) {
                                appState.playTrack(track, inList: appState.playHistory)
                            }
                        }
                    }
                    .padding(12)
                    .whaleGlassCard()
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
    }

    private var createPlaylistModal: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建歌单").font(.headline)
            TextField("输入歌单名称", text: $newPlaylistName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showCreatePlaylistSheet = false }
                Button("创建") {
                    appState.createPlaylist(name: newPlaylistName)
                    showCreatePlaylistSheet = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var importExternalSheetModal: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("导入外部歌单链接").font(.headline)
            Picker("解析音源", selection: $importPluginId) {
                ForEach(appState.enabledPlugins) { plugin in
                    Text(plugin.name).tag(plugin.id)
                }
            }
            TextField("粘贴歌单分享链接或 ID", text: $importSheetURL)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showImportSheetModal = false }
                Button("导入") {
                    let pid = importPluginId
                    let url = importSheetURL
                    showImportSheetModal = false
                    Task { await appState.importExternalSheet(pluginId: pid, urlLike: url) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(importPluginId.isEmpty || importSheetURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
