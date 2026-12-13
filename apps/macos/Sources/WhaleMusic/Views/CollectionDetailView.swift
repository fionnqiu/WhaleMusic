import SwiftUI
import WhaleCoreBindings

/// Unified detail container for playlists, cloud playlists, albums, artists, and charts.
///
/// One implementation serves every collection kind so play-all, sorting, in-detail filtering,
/// multi-select, "存入歌单", and download-all behave identically no matter how the user got here.
struct CollectionDetailView: View {
    let route: CollectionDetailRoute
    @Bindable var appState: AppState

    // 只在数据、筛选或排序变化时重算列表，避免每行勾选都重复排序。
    @State private var sheet: FfiMusicSheet? {
        didSet { refreshVisibleTracks() }
    }
    @State private var visibleTracks: [FfiTrack] = []
    @State private var savingFavorites = false
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var filterQuery = ""
    @State private var isFilterVisible = false
    @State private var sortMode: PlaylistSortMode = .default
    @State private var selection = TrackSelectionModel()
    @State private var showAddSongsSheet = false
    @State private var showStoreToPlaylistSheet = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var allTracks: [FfiTrack] { sheet?.tracks ?? [] }

    private func refreshVisibleTracks() {
        visibleTracks = TrackListLogic.visible(allTracks, query: filterQuery, sort: sortMode)
    }

    private var isCustomPlaylist: Bool {
        route.kind == .library && !(route.playlistId ?? "").isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 14)

            Divider()

            content
        }
        .navigationTitle(route.title)
        .task(id: route.id) {
            // 同一视图切换详情时先清空旧数据，整单操作只消费完整结果。
            sheet = nil
            selection.exit()
            filterQuery = ""
            isFilterVisible = false
            sortMode = appState.playlistSortMode(for: route.sortStorageKey)
            await loadDetail()
        }
        .onChange(of: filterQuery) { _, _ in refreshVisibleTracks() }
        .onChange(of: appState.playlists) { _, _ in
            // Self-created playlists can be edited from elsewhere; keep the open detail in sync.
            if isCustomPlaylist, !isLoading {
                Task { await loadDetail() }
            }
        }
        .sheet(isPresented: $showAddSongsSheet) {
            AddSongsToPlaylistSheet(playlistId: route.playlistId ?? "") {
                Task { await loadDetail() }
            }
            .environment(appState)
        }
        .sheet(isPresented: $showStoreToPlaylistSheet) {
            StoreToPlaylistSheet(tracks: selection.isActive ? selection.selectedTracks(from: allTracks) : allTracks)
                .environment(appState)
        }
        .overlay(alignment: .bottom) {
            if selection.isActive {
                MultiSelectActionBar(
                    selectedCount: selection.selectedUids.count,
                    totalCount: visibleTracks.count,
                    isFavoritesContext: false,
                    isCustomPlaylist: isCustomPlaylist,
                    customPlaylists: appState.customPlaylists,
                    onExit: { withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) { selection.exit() } },
                    onToggleSelectAll: { selection.toggleSelectAll(visibleTracks.map(\.uid)) },
                    onFavorite: { batchFavorite(adding: true) },
                    onUnfavorite: { batchFavorite(adding: false) },
                    onAddToQueue: { batchAddToQueue() },
                    onAddToPlaylist: { playlist in batchAddToPlaylist(playlist) },
                    onDownload: { quality in batchDownload(quality) },
                    onRemoveFromPlaylist: { batchRemoveFromPlaylist() }
                )
                .disabled(savingFavorites)
                .padding(.bottom, 92)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    // MARK: - Header
    private var header: some View {
        HStack(alignment: .top, spacing: 18) {
            TrackArtworkView(
                urlString: sheet?.coverUrl ?? route.coverUrl,
                size: 112,
                cornerRadius: WhaleRadius.artworkLarge
            )
            .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 6)

            VStack(alignment: .leading, spacing: 6) {
                Text(route.kindLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WhaleTheme.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(WhaleTheme.accentSoft, in: Capsule())

                Text(sheet?.title ?? route.title)
                    .font(.title2.bold())
                    .lineLimit(2)

                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if let desc = sheet?.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                // 云端/第三方歌单统一保留三项核心操作：播放全部、存入歌单、下载全部（自建歌单第二项为「添加歌曲」）
                HStack(spacing: 10) {
                    Button {
                        // 播放全部沿用当前排序，筛选仅影响列表内逐行播放。
                        let tracks = filterQuery.isEmpty ? visibleTracks
                            : TrackListLogic.visible(allTracks, query: "", sort: sortMode)
                        if let first = tracks.first {
                            appState.playTrack(first, inList: tracks)
                        }
                    } label: {
                        // 显式单行与固定水平理想宽度，彻底避免窄宽或字体缩放时「播放全部」被折成两行；曲目数已在上方副标题展示
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.caption.weight(.semibold))
                            Text("播放全部")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.whalePrimary)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(allTracks.isEmpty)

                    if isCustomPlaylist {
                        Button {
                            showAddSongsSheet = true
                        } label: {
                            Text("添加歌曲")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.whaleSecondary)
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        Button {
                            showStoreToPlaylistSheet = true
                        } label: {
                            Text("存入歌单")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.whaleSecondary)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(allTracks.isEmpty)
                    }

                    Menu {
                        Button("使用默认音质下载") {
                            appState.enqueueDownload(tracks: allTracks)
                        }
                        ForEach(FfiAudioQuality.allCases) { quality in
                            Button(quality.displayName) {
                                appState.enqueueDownload(tracks: allTracks, quality: quality)
                            }
                        }
                    } label: {
                        // 与次级按钮保持一致的圆角表面、字号与基线高度，避免无边框菜单文字视觉漂浮
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down.circle")
                                .font(.caption.weight(.medium))
                            Text("下载全部")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(minHeight: 28)
                        .background(
                            Color.primary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(allTracks.isEmpty)
                }
                .padding(.top, 4)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 8) {
                Button {
                    appState.closeCollection()
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                .buttonStyle(.whaleSecondary(compact: true))

                HStack(spacing: 8) {
                    Button {
                        withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive)) {
                            isFilterVisible.toggle()
                            if !isFilterVisible { filterQuery = "" }
                        }
                    } label: {
                        Image(systemName: isFilterVisible ? "magnifyingglass.circle.fill" : "magnifyingglass.circle")
                    }
                    .buttonStyle(.whaleSecondary(compact: true))
                    .help("在当前列表中筛选")

                    Menu {
                        ForEach(PlaylistSortMode.allCases) { mode in
                            Button {
                                applySort(mode)
                            } label: {
                                if mode == sortMode {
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
                            if selection.isActive {
                                selection.exit()
                            } else {
                                selection.enter()
                            }
                        }
                    } label: {
                        Image(systemName: selection.isActive ? "checkmark.circle.fill" : "checklist")
                    }
                    .buttonStyle(.whaleSecondary(compact: true))
                    .help("批量多选")
                    .disabled(visibleTracks.isEmpty)
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if isFilterVisible {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("筛选歌名、歌手或专辑", text: $filterQuery)
                        .textFieldStyle(.plain)
                    if !filterQuery.isEmpty {
                        Button { filterQuery = "" } label: {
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

    private var subtitleText: String {
        var parts: [String] = []
        if let artist = sheet?.artist, !artist.isEmpty {
            parts.append(artist)
        }
        if route.kind != .library {
            parts.append(appState.pluginName(for: route.pluginId))
        }
        parts.append("\(allTracks.count) 首歌曲")
        return parts.joined(separator: " · ")
    }

    // MARK: - Content
    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView("正在加载曲目…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if loadFailed {
            ContentUnavailableView(
                "加载失败",
                systemImage: "exclamationmark.triangle",
                description: Text("当前音源暂时不可用，请稍后重试。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleTracks.isEmpty {
            ContentUnavailableView(
                filterQuery.trimmingCharacters(in: .whitespaces).isEmpty ? "暂无歌曲" : "未找到匹配歌曲",
                systemImage: "music.note.list",
                description: Text(
                    filterQuery.trimmingCharacters(in: .whitespaces).isEmpty
                        ? "当前列表还没有可播放的曲目"
                        : "尝试更换关键词，或点击取消显示全部曲目"
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    // 捕获值类型快照，懒加载时按需取行，避免复制整表枚举元组。
                    let tracks = visibleTracks
                    ForEach(tracks.indices, id: \.self) { idx in
                        let track = tracks[idx]
                        TrackRowView(
                            track: track,
                            index: idx,
                            appState: appState,
                            onPlay: { appState.playTrack(track, inList: tracks) },
                            selectionMode: selection.isActive,
                            isSelected: selection.isSelected(track.uid),
                            onToggleSelect: {
                                if selection.isActive {
                                    selection.toggle(track.uid)
                                } else {
                                    selection.enter(with: track.uid)
                                }
                            },
                            extraMenuItems: isCustomPlaylist
                                ? AnyView(
                                    Button("从歌单移除", role: .destructive) {
                                        removeSingleFromPlaylist(track)
                                    }
                                )
                                : nil
                        )
                        .id(track.uid)
                    }
                }
                .padding(14)
            }
            .padding(.bottom, selection.isActive ? 170 : 96)
        }
    }

    // MARK: - Loading
    private var needsPagination: Bool {
        // QQ 歌单第一页已由内核汇总，QQ 榜单和网易云各详情接口忽略页码。
        switch route.pluginId.lowercased() {
        case "tx", "qq", "builtin_qq":
            return route.kind == .album || route.kind == .artist
        case "kg", "kugou", "builtin_kugou":
            return route.kind != .library
        default:
            return false
        }
    }

    private func loadDetail() async {
        // A self-created playlist always resolves from local storage; never fall through to a platform API.
        if route.kind == .library {
            if let preloaded = route.preloaded {
                let fresh = (try? appState.engine.getPlaylistTracks(playlistId: preloaded.rawId)) ?? preloaded.tracks
                let topCover = fresh.first {
                    !($0.artworkUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                }?.artworkUrl
                sheet = FfiMusicSheet(
                    pluginId: preloaded.pluginId,
                    rawId: preloaded.rawId,
                    title: preloaded.title,
                    artist: preloaded.artist,
                    coverUrl: topCover ?? preloaded.coverUrl,
                    description: preloaded.description,
                    playCount: preloaded.playCount,
                    tracks: fresh,
                    extraJson: preloaded.extraJson
                )
            } else {
                sheet = FfiMusicSheet(
                    pluginId: "library",
                    rawId: route.rawId,
                    title: route.title,
                    artist: nil,
                    coverUrl: route.coverUrl,
                    description: nil,
                    playCount: nil,
                    tracks: [],
                    extraJson: route.extraJson
                )
            }
            isLoading = false
            loadFailed = false
            return
        }

        // 缓存命中和网络回写必须属于打开详情时的同一账号会话。
        let owner = route.kind == .cloudSheet ? appState.cloudDetailOwner : nil
        if route.kind == .cloudSheet, owner?.platformId != route.pluginId || owner != appState.cloudOwner {
            isLoading = false
            loadFailed = true
            return
        }
        if !needsPagination, let preloaded = route.preloaded, !preloaded.tracks.isEmpty {
            sheet = preloaded
            isLoading = false
            loadFailed = false
            return
        }

        var cached: FfiMusicSheet?
        if let owner {
            cached = appState.cachedCloudSheetDetail(
                platformId: owner.platformId, userId: owner.userId, detailKey: route.extraJson
            )
        } else if route.kind == .sheet {
            cached = appState.cachedPublicSheet(route)
        }
        if let cached {
            sheet = cached
            isLoading = false
            loadFailed = false
            return
        }

        isLoading = true
        loadFailed = false
        defer {
            if !Task.isCancelled { isLoading = false }
        }

        func fetchPage(_ page: UInt32) async throws -> FfiMusicSheet {
            try Task.checkCancellation()
            switch route.kind {
            case .album:
                return try await appState.engine.getAlbumInfo(
                    pluginId: route.pluginId,
                    extraJson: route.extraJson,
                    page: page
                )
            case .artist:
                return try await appState.engine.getArtistWorks(
                    pluginId: route.pluginId,
                    extraJson: route.extraJson,
                    page: page
                )
            case .topList:
                let tracks = try await appState.engine.getTopListDetail(
                    pluginId: route.pluginId,
                    extraJson: route.extraJson,
                    page: page
                )
                return FfiMusicSheet(
                    pluginId: route.pluginId,
                    rawId: route.rawId,
                    title: route.title,
                    artist: nil,
                    coverUrl: route.coverUrl,
                    description: nil,
                    playCount: nil,
                    tracks: tracks,
                    extraJson: route.extraJson
                )
            case .sheet, .cloudSheet, .library:
                return try await appState.engine.getMusicSheetInfo(
                    pluginId: route.pluginId,
                    extraJson: route.extraJson,
                    page: page
                )
            }
        }

        do {
            var result = try await fetchPage(1)
            if needsPagination {
                // 保留第一页元数据，按平台顺序合并；重复页无新增时停止，避免无限请求。
                // 内核会过滤无效项，短页仍可能有下一页，以空页或无新增为结束条件。
                var seen = Set<String>()
                result.tracks = result.tracks.filter { seen.insert($0.uid).inserted }
                var page: UInt32 = 1
                while !result.tracks.isEmpty {
                    page += 1
                    let next = try await fetchPage(page)
                    let additions = next.tracks.filter { seen.insert($0.uid).inserted }
                    guard !additions.isEmpty else { break }
                    result.tracks.append(contentsOf: additions)
                }
            }
            // 仅提交完整结果，后续页失败时不会把部分曲目当作整单。
            try Task.checkCancellation()
            guard owner == nil || owner == appState.cloudOwner else { return }
            sheet = result
            if let owner {
                appState.saveCachedCloudSheetDetail(
                    platformId: route.pluginId,
                    userId: owner.userId,
                    detailKey: route.extraJson,
                    sheet: result
                )
            } else if route.kind == .sheet {
                appState.savePublicSheet(result, for: route)
            }
        } catch {
            guard owner == nil || owner == appState.cloudOwner else { return }
            guard !Task.isCancelled else { return }
            loadFailed = true
            appState.showError("加载详情失败：\(appState.describeError(error))")
        }
    }

    private func applySort(_ mode: PlaylistSortMode) {
        sortMode = mode
        refreshVisibleTracks()
        appState.setPlaylistSortMode(mode, for: route.sortStorageKey)
    }

    // MARK: - Batch Actions
    private func requireSelection() -> [FfiTrack] {
        let list = selection.selectedTracks(from: allTracks)
        if list.isEmpty {
            appState.showToast("请先选择歌曲")
        }
        return list
    }

    private func batchFavorite(adding: Bool) {
        let list = requireSelection()
        guard !savingFavorites, !list.isEmpty else { return }
        let submitted = selection.selectedUids
        savingFavorites = true
        Task {
            defer { savingFavorites = false }
            // 失败时保留选择；写入期间若重新勾选，也不能清掉新的选择。
            if let count = await appState.persistFavoritesBatch(tracks: list, adding: adding) {
                if selection.selectedUids == submitted { exitSelection() }
                if adding {
                    appState.showToast(count > 0 ? "已收藏 \(count) 首歌曲" : "所选歌曲均已在「收藏」中")
                } else {
                    appState.showToast(count > 0 ? "已取消收藏 \(count) 首歌曲" : "所选歌曲均未收藏")
                }
            }
        }
    }

    private func batchAddToQueue() {
        let list = requireSelection()
        guard !list.isEmpty else { return }
        exitSelection()
        let added = appState.addTracksToQueue(list)
        appState.showToast(added > 0 ? "已将 \(added) 首歌曲添加到播放列表" : "所选歌曲均已在播放列表中")
    }

    private func batchAddToPlaylist(_ playlist: FfiPlaylist) {
        let list = requireSelection()
        guard !list.isEmpty else { return }
        exitSelection()
        appState.addTracks(list, toPlaylist: playlist)
    }

    private func batchDownload(_ quality: FfiAudioQuality) {
        let list = requireSelection()
        guard !list.isEmpty else { return }
        exitSelection()
        appState.enqueueDownload(tracks: list, quality: quality)
    }

    private func batchRemoveFromPlaylist() {
        guard isCustomPlaylist, let playlistId = route.playlistId else { return }
        let list = requireSelection()
        guard !list.isEmpty else { return }
        let uids = list.map(\.uid)
        exitSelection()
        applyOptimisticRemoval(uids: uids)
        if appState.removeTracksFromPlaylist(playlistId: playlistId, trackUids: uids) {
            appState.showToast("已从歌单移除 \(uids.count) 首歌曲")
        } else {
            Task { await loadDetail() }
        }
    }

    private func removeSingleFromPlaylist(_ track: FfiTrack) {
        guard isCustomPlaylist, let playlistId = route.playlistId else { return }
        applyOptimisticRemoval(uids: [track.uid])
        if appState.removeTracksFromPlaylist(playlistId: playlistId, trackUids: [track.uid]) {
            appState.showToast("已从歌单移除「\(track.title)」")
        } else {
            Task { await loadDetail() }
        }
    }

    /// Removes rows immediately and refreshes the cover from the remaining tracks,
    /// so the UI never waits on the write transaction.
    private func applyOptimisticRemoval(uids: [String]) {
        guard let sheet else { return }
        let removeSet = Set(uids)
        let remaining = sheet.tracks.filter { !removeSet.contains($0.uid) }
        let nextCover = remaining.first {
            !($0.artworkUrl ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        }?.artworkUrl
        self.sheet = FfiMusicSheet(
            pluginId: sheet.pluginId,
            rawId: sheet.rawId,
            title: sheet.title,
            artist: sheet.artist,
            coverUrl: nextCover,
            description: sheet.description,
            playCount: sheet.playCount,
            tracks: remaining,
            extraJson: sheet.extraJson
        )
    }

    private func exitSelection() {
        withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
            selection.exit()
        }
    }
}

/// Picker for storing a collection's tracks into a self-created playlist.
struct StoreToPlaylistSheet: View {
    let tracks: [FfiTrack]
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("存入歌单")
                .font(.headline)
            Text("将所选 \(tracks.count) 首歌曲存入一个自建歌单")
                .font(.caption)
                .foregroundStyle(.secondary)

            if appState.customPlaylists.isEmpty {
                Text("暂无自定义歌单，可在下方新建。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List(appState.customPlaylists) { playlist in
                    Button {
                        appState.addTracks(tracks, toPlaylist: playlist)
                        dismiss()
                    } label: {
                        HStack {
                            Text(playlist.name)
                            Spacer()
                            Text("\(playlist.trackCount) 首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.whaleContent)
                }
                .frame(height: 200)
            }

            HStack(spacing: 8) {
                TextField("新建歌单名称", text: $newName)
                    .textFieldStyle(.roundedBorder)
                Button("新建并存入") {
                    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    appState.createPlaylist(name: trimmed)
                    if let created = appState.playlists.first(where: { $0.name == trimmed }) {
                        appState.addTracks(tracks, toPlaylist: created)
                    }
                    dismiss()
                }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Search-driven picker for adding songs into a self-created playlist.
struct AddSongsToPlaylistSheet: View {
    let playlistId: String
    let onAdded: () -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [FfiTrack] = []
    @State private var isSearching = false
    // 搜索结果会被替换，独立保存勾选时的曲目和顺序，确保计数与提交一致。
    @State private var selected: [String: FfiTrack] = [:]
    @State private var selectedOrder: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加歌曲")
                .font(.headline)

            HStack(spacing: 8) {
                TextField("搜索歌曲、歌手、专辑或歌单", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Button("搜索") { Task { await search() } }
                    .buttonStyle(.whalePrimary)
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
            }

            if isSearching {
                ProgressView("正在聚合搜索全部音源…")
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else if results.isEmpty {
                ContentUnavailableView(
                    "输入关键词开始搜索",
                    systemImage: "magnifyingglass",
                    description: Text("搜索结果将跨全部已启用音源聚合去重。")
                )
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                List(results, id: \.uid) { track in
                    let isSelected = selected[track.uid] != nil
                    Button {
                        if selected.removeValue(forKey: track.uid) != nil {
                            selectedOrder.removeAll { $0 == track.uid }
                        } else {
                            selected[track.uid] = track
                            selectedOrder.append(track.uid)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? WhaleTheme.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).lineLimit(1)
                                Text("\(appState.pluginName(for: track.pluginId)) · \(track.artist)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.whaleContent)
                }
                .frame(height: 280)
            }

            HStack {
                Text("已选 \(selected.count) 首")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                Button("添加") { addSelected() }
                    .buttonStyle(.whalePrimary)
                    .disabled(selected.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520, height: 520)
    }

    private func search() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let result = try await appState.engine.searchAllSorted(
                query: trimmed,
                page: 1,
                searchType: .music,
                preferredSource: nil
            )
            results = result.tracks
        } catch {
            appState.showError("搜索失败：\(appState.describeError(error))")
        }
    }

    private func addSelected() {
        let tracks = selectedOrder.compactMap { selected[$0] }
        guard !tracks.isEmpty else { return }
        do {
            try appState.engine.addTracksToPlaylist(playlistId: playlistId, tracks: tracks)
            appState.refreshLibraryData()
            appState.showToast("已添加 \(tracks.count) 首歌曲")
            onAdded()
            dismiss()
        } catch {
            appState.showError("添加歌曲失败：\(appState.describeError(error))")
        }
    }
}
