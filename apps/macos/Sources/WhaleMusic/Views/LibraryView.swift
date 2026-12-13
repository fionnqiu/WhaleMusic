import SwiftUI
import WhaleCoreBindings

/// Unified music library covering Favorites, Playlists (self-created, imported, and cloud),
/// Local Music, and Play History, driven by the level-2 sidebar items under `我的曲库`.
struct LibraryView: View {
    @Bindable var appState: AppState
    let section: SidebarLibrarySection

    @State private var showCreatePlaylistSheet = false
    @State private var newPlaylistName = ""
    @State private var showImportSheetModal = false
    @State private var importPluginId = ""
    @State private var importSheetURL = ""
    @State private var favoritesFilter = ""
    @State private var isFavoritesFilterVisible = false
    @State private var favoritesSort: PlaylistSortMode = .default
    @State private var favoritesSelection = TrackSelectionModel()
    @State private var historySelection = TrackSelectionModel()
    @State private var localSelection = TrackSelectionModel()
    @State private var pendingLocalDeletion: [FfiLocalTrack] = []
    @State private var showLocalDeleteConfirm = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum SidebarLibrarySection: String, CaseIterable, Identifiable {
        case favorites = "喜欢的音乐"
        case playlists = "歌单"
        case local = "本地音乐"
        case history = "最近播放"
        var id: String { rawValue }
    }

    private var visibleFavorites: [FfiTrack] {
        TrackListLogic.visible(appState.favorites, query: favoritesFilter, sort: favoritesSort)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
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
        .task(id: section) {
            if section == .favorites {
                favoritesSort = appState.playlistSortMode(for: "favorites")
            }
        }
    }

    // MARK: - Header
    private var header: some View {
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
                .buttonStyle(.whaleSecondary)
                .disabled(appState.enabledPlugins.isEmpty)

                Button("新建歌单") {
                    newPlaylistName = ""
                    showCreatePlaylistSheet = true
                }
                .buttonStyle(.whalePrimary)
            } else if section == .local {
                Button("导入本地音频") {
                    let urls = BookmarkManager.shared.pickAudioFiles()
                    if !urls.isEmpty {
                        appState.importAudioFiles(urls)
                    }
                }
                .buttonStyle(.whaleSecondary)
                .disabled(appState.isScanningLocal)

                Button("扫描本地目录") {
                    if let url = BookmarkManager.shared.pickDirectory(
                        title: "选择本地音乐文件夹",
                        prompt: "授权并扫描",
                        persistAsDownloadDir: false
                    ) {
                        appState.scanLocalDirectory(url.path)
                    }
                }
                // The scan can take a while, so the button reports its own progress.
                .buttonStyle(.whaleLoading(.primary, isLoading: appState.isScanningLocal))
                .disabled(appState.isScanningLocal)
            } else if section == .favorites {
                Button {
                    withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive)) {
                        isFavoritesFilterVisible.toggle()
                        if !isFavoritesFilterVisible { favoritesFilter = "" }
                    }
                } label: {
                    Image(systemName: isFavoritesFilterVisible
                        ? "magnifyingglass.circle.fill"
                        : "magnifyingglass.circle")
                }
                .buttonStyle(.whaleSecondary(compact: true))
                .help("在收藏中筛选")

                Menu {
                    ForEach(PlaylistSortMode.allCases) { mode in
                        Button {
                            favoritesSort = mode
                            appState.setPlaylistSortMode(mode, for: "favorites")
                        } label: {
                            if mode == favoritesSort {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("排序方式")

                Button {
                    withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                        if favoritesSelection.isActive {
                            favoritesSelection.exit()
                        } else {
                            favoritesSelection.enter()
                        }
                    }
                } label: {
                    Image(systemName: favoritesSelection.isActive ? "checkmark.circle.fill" : "checklist")
                }
                .buttonStyle(.whaleSecondary(compact: true))
                .help("批量多选")
                .disabled(appState.favorites.isEmpty)
            } else if section == .history {
                Button {
                    withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                        if historySelection.isActive {
                            historySelection.exit()
                        } else {
                            historySelection.enter()
                        }
                    }
                } label: {
                    Image(systemName: historySelection.isActive ? "checkmark.circle.fill" : "checklist")
                }
                .buttonStyle(.whaleSecondary(compact: true))
                .help("批量多选")
                .disabled(appState.playHistory.isEmpty)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if section == .favorites, isFavoritesFilterVisible {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("筛选歌名、歌手或专辑", text: $favoritesFilter)
                        .textFieldStyle(.plain)
                    if !favoritesFilter.isEmpty {
                        Button { favoritesFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.whaleContent)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .whaleGlassCapsule(interactive: true)
                .frame(maxWidth: 320)
                .offset(y: 44)
            }
        }
    }

    private var sectionSubtitle: String {
        switch section {
        case .favorites:
            return "已收藏 \(appState.favorites.count) 首歌曲"
        case .playlists:
            return "自建与导入 \(appState.customPlaylists.count) 个 · 云端 \(appState.cloudSheets.count) 个"
        case .local:
            return "已索引 \(appState.localTracks.count) 首本地音频"
        case .history:
            return "最近播放记录 \(appState.playHistory.count) 首（保留最新 500 条）"
        }
    }

    // MARK: - Favorites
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
                        Text("共 \(visibleFavorites.count) 首")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("播放全部") {
                            if let first = visibleFavorites.first {
                                appState.playTrack(first, inList: visibleFavorites)
                            }
                        }
                        .buttonStyle(.whalePrimary(compact: true))
                        .disabled(visibleFavorites.isEmpty)

                        Menu {
                            Button("使用默认音质下载") {
                                appState.enqueueDownload(tracks: visibleFavorites)
                            }
                            ForEach(FfiAudioQuality.allCases) { quality in
                                Button(quality.displayName) {
                                    appState.enqueueDownload(tracks: visibleFavorites, quality: quality)
                                }
                            }
                        } label: {
                            Label("全部下载", systemImage: "arrow.down.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    if visibleFavorites.isEmpty {
                        ContentUnavailableView(
                            "未找到匹配歌曲",
                            systemImage: "magnifyingglass",
                            description: Text("尝试更换关键词，或点击取消显示全部曲目")
                        )
                        .padding(28)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(visibleFavorites.enumerated()), id: \.element.uid) { idx, track in
                                TrackRowView(
                                    track: track,
                                    index: idx,
                                    appState: appState,
                                    onPlay: { appState.playTrack(track, inList: visibleFavorites) },
                                    selectionMode: favoritesSelection.isActive,
                                    isSelected: favoritesSelection.isSelected(track.uid),
                                    onToggleSelect: {
                                        if favoritesSelection.isActive {
                                            favoritesSelection.toggle(track.uid)
                                        } else {
                                            favoritesSelection.enter(with: track.uid)
                                        }
                                    }
                                )
                            }
                        }
                        .padding(12)
                        .whaleGlassCard()
                    }
                }
            }
            .padding(24)
            .padding(.bottom, favoritesSelection.isActive ? 190 : 96)
        }
        .overlay(alignment: .bottom) {
            if favoritesSelection.isActive {
                MultiSelectActionBar(
                    selectedCount: favoritesSelection.selectedUids.count,
                    totalCount: visibleFavorites.count,
                    isFavoritesContext: true,
                    isCustomPlaylist: false,
                    customPlaylists: appState.customPlaylists,
                    onExit: { withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) { favoritesSelection.exit() } },
                    onToggleSelectAll: { favoritesSelection.toggleSelectAll(visibleFavorites.map(\.uid)) },
                    onFavorite: {},
                    onUnfavorite: { batchUnfavorite() },
                    onAddToQueue: { batchAddToQueue(selection: favoritesSelection, source: appState.favorites) },
                    onAddToPlaylist: { playlist in batchAddToPlaylist(playlist, selection: favoritesSelection, source: appState.favorites) },
                    onDownload: { quality in batchDownload(quality, selection: favoritesSelection, source: appState.favorites) },
                    onRemoveFromPlaylist: {}
                )
                .padding(.bottom, 92)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Playlists
    private var playlistsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                accountCard

                cloudSection

                customSection
            }
            .padding(24)
            .padding(.bottom, 96)
        }
    }

    private var accountCard: some View {
        HStack(spacing: 14) {
            if let account = appState.currentAccount, account.loggedIn {
                TrackArtworkView(urlString: account.avatarUrl, size: 46, cornerRadius: 23)
                    .overlay(Circle().strokeBorder(WhaleTheme.accentColor.opacity(0.3), lineWidth: 1))
            } else {
                Image(systemName: "person.fill")
                    .font(.title3)
                    .foregroundStyle(WhaleTheme.accentColor)
                    .frame(width: 46, height: 46)
                    .background(WhaleTheme.accentSoft, in: Circle())
            }

            VStack(alignment: .leading, spacing: 3) {
                if let account = appState.currentAccount, account.loggedIn {
                    HStack(spacing: 8) {
                        Text(account.nickname ?? PlatformIdentity.displayName(account.platformId))
                            .font(.headline)
                            .lineLimit(1)
                        if account.isVip {
                            // VIP badge reflects core's strictly validated `is_vip` only.
                            Text(account.vipLabel ?? "VIP")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(account.userId.map { "已登录 · ID \($0)" } ?? "已登录账号")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("登录音乐平台账号")
                        .font(.headline)
                    Text("选择平台登录，同步头像资料与云端歌单")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if appState.isRefreshingAccounts {
                ProgressView().controlSize(.small)
            }

            Menu {
                ForEach(appState.loginSupportedPlatforms) { platform in
                    Button {
                        appState.selectMinePlatform(platform.id)
                    } label: {
                        HStack {
                            Text(PlatformIdentity.displayName(platform.id))
                            Text(appState.isPlatformLoggedIn(platform.id) ? "已登录" : "未登录")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                Button("管理平台账号…") { appState.openSettings(tab: .accounts) }
                if let account = appState.currentAccount, account.loggedIn {
                    Button("退出当前平台登录", role: .destructive) {
                        Task { await appState.logoutPlatform(account.platformId) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if !appState.mineActivePlatformId.isEmpty {
                        PlatformBadgeView(platformId: appState.mineActivePlatformId, size: 18)
                    }
                    Text(platformMenuLabel)
                        .font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(WhaleTheme.accentSoft, in: Capsule())
                .foregroundStyle(WhaleTheme.accentColor)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(16)
        .whaleGlassCard()
    }

    private var platformMenuLabel: String {
        guard !appState.mineActivePlatformId.isEmpty else { return "选择平台" }
        return PlatformIdentity.shortName(appState.mineActivePlatformId)
    }

    private var cloudSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if !appState.mineActivePlatformId.isEmpty {
                    PlatformBadgeView(platformId: appState.mineActivePlatformId, size: 20)
                }
                Text("云端歌单")
                    .font(.title3.bold())
                Spacer()
                if appState.isActivePlatformLoggedIn, !appState.cloudSheets.isEmpty {
                    Button("全部同步到本地") {
                        Task { await appState.syncAllCloudPlaylistsToLocal() }
                    }
                    .buttonStyle(.whaleLoading(.secondary, isLoading: appState.isSyncingCloudCopies, compact: true))
                    .disabled(appState.isSyncingCloudCopies)
                }
                if appState.isActivePlatformLoggedIn {
                    Button("刷新") {
                        Task { await appState.syncCloudForCurrentSelection(forceReload: true) }
                    }
                    // Inline progress instead of a detached spinner: the status sits on the
                    // control that owns the operation.
                    .buttonStyle(
                        .whaleLoading(.secondary, isLoading: appState.isLoadingCloudSheets, compact: true)
                    )
                    .disabled(appState.isLoadingCloudSheets)
                }
            }

            if !appState.isActivePlatformLoggedIn {
                ContentUnavailableView(
                    "尚未登录平台账号",
                    systemImage: "cloud",
                    description: Text("在上方选择平台并登录后，即可在此查看该账号的云端歌单。")
                )
                .padding(24)
                .frame(maxWidth: .infinity)
                .whaleGlassCard()
            } else if appState.cloudSheets.isEmpty, !appState.isLoadingCloudSheets {
                ContentUnavailableView(
                    "当前账号暂无可展示的云端歌单",
                    systemImage: "music.note.list"
                )
                .padding(24)
                .frame(maxWidth: .infinity)
                .whaleGlassCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 14)], spacing: 14) {
                    ForEach(appState.cloudSheets) { sheet in
                        Button {
                            appState.openCloudSheet(sheet)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                TrackArtworkView(
                                    urlString: sheet.coverUrl,
                                    size: 150,
                                    cornerRadius: WhaleRadius.innerControl
                                )
                                .frame(maxWidth: .infinity)
                                Text(sheet.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                    .frame(height: 38, alignment: .top)
                            }
                        }
                        .buttonStyle(.whaleContent)
                        .contextMenu {
                            Button("同步到本地歌单") {
                                Task { await appState.syncCloudPlaylistToLocal(sheet) }
                            }
                            .disabled(appState.isSyncingCloudCopies)
                        }
                    }
                }
            }
            // 同步副本来自本地数据库，退出账号、无网或平台停用时仍可直接打开。
            let copies = appState.syncedCloudPlaylists
            if !copies.isEmpty {
                Text("已同步到本地").font(.title3.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 14)], spacing: 14) {
                    ForEach(copies) { playlist in
                        Button {
                            appState.openLocalPlaylist(playlist)
                        } label: {
                            HStack {
                                TrackArtworkView(urlString: playlist.coverUrl, size: 48, cornerRadius: 8)
                                VStack(alignment: .leading) {
                                    Text(playlist.name).lineLimit(1)
                                    Text("\(playlist.trackCount) 首歌曲").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.whaleContent)
                    }
                }
            }
        }
    }

    private var customSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义歌单")
                .font(.title3.bold())

            if appState.customPlaylists.isEmpty {
                ContentUnavailableView(
                    "暂无自定义歌单",
                    systemImage: "music.note.list",
                    description: Text("点击右上角「新建歌单」，或通过「导入外部歌单」把分享链接存为本地歌单。")
                )
                .padding(24)
                .frame(maxWidth: .infinity)
                .whaleGlassCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 14)], spacing: 14) {
                    ForEach(appState.customPlaylists) { playlist in
                        Button {
                            appState.openLocalPlaylist(playlist)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                TrackArtworkView(
                                    urlString: playlist.coverUrl,
                                    size: 150,
                                    cornerRadius: WhaleRadius.innerControl
                                )
                                .frame(maxWidth: .infinity)
                                Text(playlist.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                    .frame(height: 38, alignment: .top)
                                Text("\(playlist.trackCount) 首歌曲")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.whaleContent)
                        .contextMenu {
                            Button("删除歌单", role: .destructive) {
                                appState.deletePlaylist(playlist)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Local Music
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
                        "暂无本地音频",
                        systemImage: "folder.badge.plus",
                        description: Text("点击右上角「导入本地音频」或「扫描本地目录」，授权后将自动读取 MP3 / FLAC / M4A / WAV / OGG 元数据。")
                    )
                    .padding(36)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    let mappedTracks = appState.localTracks.map { $0.asFfiTrack() }
                    HStack {
                        Button(localSelection.isActive ? "完成" : "多选") {
                            if localSelection.isActive { localSelection.exit() } else { localSelection.enter() }
                        }
                        if localSelection.isActive {
                            localBatchActions(mappedTracks)
                        } else {
                            Text("已索引 \(mappedTracks.count) 首本地歌曲")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("播放全部") {
                                if let first = mappedTracks.first {
                                    appState.playTrack(first, inList: mappedTracks)
                                }
                            }
                            .buttonStyle(.whalePrimary(compact: true))
                        }
                    }

                    LazyVStack(spacing: 4) {
                        ForEach(Array(appState.localTracks.enumerated()), id: \.element.id) { idx, local in
                            localRow(local, index: idx, all: appState.localTracks)
                        }
                    }
                    .padding(12)
                    .whaleGlassCard()
                }
            }
            .padding(24)
            .padding(.bottom, 96)
        }
        .onChange(of: appState.localTracks.map(\.id)) { _, ids in
            localSelection.selectedUids.formIntersection(ids.map { "local:\($0)" })
            if ids.isEmpty { localSelection.exit() }
        }
        .alert("从磁盘删除音频？", isPresented: $showLocalDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除文件", role: .destructive) {
                removeLocalItems(pendingLocalDeletion, deleteFile: true)
            }
        } message: {
            if pendingLocalDeletion.count == 1, let item = pendingLocalDeletion.first {
                Text("将永久删除以下文件并移除曲库记录，无法撤销。\n\(item.filePath)")
            } else {
                Text("将永久删除所选 \(pendingLocalDeletion.count) 首音频及曲库记录，包括扫描目录中的原文件，无法撤销。")
            }
        }
    }

    private func localBatchActions(_ tracks: [FfiTrack]) -> some View {
        let items = appState.localTracks.filter { localSelection.isSelected($0.asFfiTrack().uid) }
        return HStack {
            Button(items.count == tracks.count ? "取消全选" : "全选") {
                localSelection.toggleSelectAll(tracks.map(\.uid))
            }
            Text("已选 \(items.count) 首")
            Spacer()
            Menu("批量操作") {
                Button("添加到播放列表") { batchAddToQueue(selection: localSelection, source: tracks) }
                Button("添加到「收藏」") { batchFavorite(selection: localSelection, source: tracks) }
                if !appState.customPlaylists.isEmpty {
                    Menu("添加到歌单") {
                        ForEach(appState.customPlaylists) { playlist in
                            Button(playlist.name) {
                                batchAddToPlaylist(playlist, selection: localSelection, source: tracks)
                            }
                        }
                    }
                }
                Divider()
                Button("仅移除记录") { removeLocalItems(items, deleteFile: false) }
                Button("同时删除文件…", role: .destructive) { confirmLocalDeletion(items) }
            }
            .fixedSize()
            .disabled(items.isEmpty || appState.isScanningLocal)
        }
    }

    private func confirmLocalDeletion(_ items: [FfiLocalTrack]) {
        // 确认框绑定快照，避免刷新后按行号误删其他歌曲。
        pendingLocalDeletion = items
        showLocalDeleteConfirm = true
    }

    private func removeLocalItems(_ items: [FfiLocalTrack], deleteFile: Bool) {
        let failed = appState.removeLocalTracks(items, deleteFile: deleteFile)
        if localSelection.isActive {
            localSelection.selectedUids = failed
            if failed.isEmpty { exit(localSelection) }
        }
    }

    private func localRow(_ local: FfiLocalTrack, index: Int, all: [FfiLocalTrack]) -> some View {
        let ffiTrack = local.asFfiTrack()
        return HStack(spacing: 12) {
            if localSelection.isActive {
                Toggle("选择\(local.title)", isOn: Binding(
                    get: { localSelection.isSelected(ffiTrack.uid) },
                    set: { selected in
                        if selected != localSelection.isSelected(ffiTrack.uid) { localSelection.toggle(ffiTrack.uid) }
                    }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
            }
            Text("\(index + 1)")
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
            Button("立即播放") {
                appState.playTrack(ffiTrack, inList: all.map { $0.asFfiTrack() })
            }
            .buttonStyle(.whaleSecondary(compact: true))

            Menu {
                Button("下一首播放") { appState.enqueueNext(ffiTrack) }
                Button("添加到播放列表") {
                    let added = appState.addTracksToQueue([ffiTrack])
                    appState.showToast(added > 0 ? "已添加到播放列表：\(ffiTrack.title)" : "该歌曲已在播放列表中")
                }
                Button(appState.favoriteIds.contains(ffiTrack.uid) ? "取消收藏" : "添加到「收藏」") {
                    appState.toggleFavorite(ffiTrack)
                }
                if !appState.customPlaylists.isEmpty {
                    Menu("添加到歌单") {
                        ForEach(appState.customPlaylists) { playlist in
                            Button(playlist.name) { appState.addTracks([ffiTrack], toPlaylist: playlist) }
                        }
                    }
                }
                Divider()
                // Removes the entry from the library index, so it is destructive even though the
                // audio file itself stays on disk.
                Button("仅移除记录") {
                    removeLocalItems([local], deleteFile: false)
                }
                .disabled(appState.isScanningLocal || localSelection.isActive)
                Button("同时删除文件…", role: .destructive) {
                    confirmLocalDeletion([local])
                }
                .disabled(appState.isScanningLocal || localSelection.isActive)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard !localSelection.isActive else { return }
            appState.playTrack(ffiTrack, inList: all.map { $0.asFfiTrack() })
        }
    }

    // MARK: - History
    private var historyView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if appState.playHistory.isEmpty {
                    ContentUnavailableView("暂无播放记录", systemImage: "clock")
                        .padding(40)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                } else {
                    HStack {
                        Text("共 \(appState.playHistory.count) 首")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("播放全部") {
                            if let first = appState.playHistory.first {
                                appState.playTrack(first, inList: appState.playHistory)
                            }
                        }
                        .buttonStyle(.whalePrimary(compact: true))
                    }

                    LazyVStack(spacing: 4) {
                        ForEach(Array(appState.playHistory.enumerated()), id: \.element.uid) { idx, track in
                            TrackRowView(
                                track: track,
                                index: idx,
                                appState: appState,
                                onPlay: { appState.playTrack(track, inList: appState.playHistory) },
                                selectionMode: historySelection.isActive,
                                isSelected: historySelection.isSelected(track.uid),
                                onToggleSelect: {
                                    if historySelection.isActive {
                                        historySelection.toggle(track.uid)
                                    } else {
                                        historySelection.enter(with: track.uid)
                                    }
                                }
                            )
                        }
                    }
                    .padding(12)
                    .whaleGlassCard()
                }
            }
            .padding(24)
            .padding(.bottom, historySelection.isActive ? 190 : 96)
        }
        .overlay(alignment: .bottom) {
            if historySelection.isActive {
                MultiSelectActionBar(
                    selectedCount: historySelection.selectedUids.count,
                    totalCount: appState.playHistory.count,
                    isFavoritesContext: false,
                    isCustomPlaylist: false,
                    customPlaylists: appState.customPlaylists,
                    onExit: { withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) { historySelection.exit() } },
                    onToggleSelectAll: { historySelection.toggleSelectAll(appState.playHistory.map(\.uid)) },
                    onFavorite: { batchFavorite(selection: historySelection, source: appState.playHistory) },
                    onUnfavorite: {},
                    onAddToQueue: { batchAddToQueue(selection: historySelection, source: appState.playHistory) },
                    onAddToPlaylist: { playlist in batchAddToPlaylist(playlist, selection: historySelection, source: appState.playHistory) },
                    onDownload: { quality in batchDownload(quality, selection: historySelection, source: appState.playHistory) },
                    onRemoveFromPlaylist: {}
                )
                .padding(.bottom, 92)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Batch Actions
    private func selected(_ selection: TrackSelectionModel, from source: [FfiTrack]) -> [FfiTrack] {
        let list = selection.selectedTracks(from: source)
        if list.isEmpty {
            appState.showToast("请先选择歌曲")
        }
        return list
    }

    private func exit(_ selection: TrackSelectionModel) {
        withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
            selection.exit()
        }
    }

    private func batchFavorite(selection: TrackSelectionModel, source: [FfiTrack]) {
        let list = selected(selection, from: source)
        guard !list.isEmpty else { return }
        let submitted = selection.selectedUids
        Task {
            if let added = await appState.persistFavoritesBatch(tracks: list, adding: true) {
                // 写入期间重新勾选的歌曲应留给下一批。
                if selection.selectedUids == submitted { exit(selection) }
                appState.showToast(added > 0 ? "已收藏 \(added) 首歌曲" : "所选歌曲均已在「收藏」中")
            }
        }
    }

    private func batchUnfavorite() {
        let list = selected(favoritesSelection, from: appState.favorites)
        guard !list.isEmpty else { return }
        let submitted = favoritesSelection.selectedUids
        Task {
            if let removed = await appState.persistFavoritesBatch(tracks: list, adding: false) {
                if favoritesSelection.selectedUids == submitted { exit(favoritesSelection) }
                appState.showToast(removed > 0 ? "已取消收藏 \(removed) 首歌曲" : "所选歌曲均未收藏")
            }
        }
    }

    private func batchAddToQueue(selection: TrackSelectionModel, source: [FfiTrack]) {
        let list = selected(selection, from: source)
        guard !list.isEmpty else { return }
        exit(selection)
        let added = appState.addTracksToQueue(list)
        appState.showToast(added > 0 ? "已将 \(added) 首歌曲添加到播放列表" : "所选歌曲均已在播放列表中")
    }

    private func batchAddToPlaylist(_ playlist: FfiPlaylist, selection: TrackSelectionModel, source: [FfiTrack]) {
        let list = selected(selection, from: source)
        guard !list.isEmpty else { return }
        exit(selection)
        appState.addTracks(list, toPlaylist: playlist)
    }

    private func batchDownload(_ quality: FfiAudioQuality, selection: TrackSelectionModel, source: [FfiTrack]) {
        let list = selected(selection, from: source)
        guard !list.isEmpty else { return }
        exit(selection)
        appState.enqueueDownload(tracks: list, quality: quality)
    }

    // MARK: - Modals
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
                .buttonStyle(.whalePrimary)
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
                .buttonStyle(.whalePrimary)
                .disabled(importPluginId.isEmpty || importSheetURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
