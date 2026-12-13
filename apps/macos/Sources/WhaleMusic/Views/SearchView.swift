import SwiftUI
import WhaleCoreBindings

/// Unified search view integrated globally across all macOS pages.
///
/// Every enabled source is searched; `whale-core` merges and deduplicates, so there is no source
/// picker. A sort menu can still pin one platform's matches first.
struct SearchView: View {
    @Bindable var appState: AppState
    var isGlobalOverlay: Bool = false
    @FocusState private var isSearchFocused: Bool
    @State private var showClearHistoryConfirm = false

    private var hasResults: Bool {
        !appState.searchTracks.isEmpty
            || !appState.searchArtists.isEmpty
            || !appState.searchAlbums.isEmpty
            || !appState.searchSheets.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
                .padding(.horizontal, 24)
                .padding(.top, isGlobalOverlay ? 16 : 20)
                .padding(.bottom, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if appState.isSearching && !hasResults {
                        ProgressView("正在聚合搜索全部音源…")
                            .frame(maxWidth: .infinity, minHeight: 260)
                    } else if !appState.searchHasSearched {
                        historySection
                    } else {
                        if hasResults || appState.searchRetryPage == nil {
                            resultsContent
                        }

                        if appState.searchCanLoadMore || appState.searchRetryPage != nil {
                            HStack {
                                Spacer()
                                if appState.isSearching {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在加载更多…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    // 部分平台失败时可以补回当前页，也可继续查看下一页。
                                    if let page = appState.searchRetryPage {
                                        Button("重试第 \(page) 页") {
                                            Task { await appState.performSearch(retry: true) }
                                        }
                                        .buttonStyle(.whaleSecondary)
                                    }
                                    if appState.searchCanLoadMore {
                                        Button("加载更多") {
                                            Task { await appState.performSearch(loadMore: true) }
                                        }
                                        .buttonStyle(.whaleSecondary)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.top, 6)
                        }
                    }
                }
                .padding(24)
                .padding(.bottom, 96)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: appState.searchFieldFocusTrigger) { _, _ in
            if !isGlobalOverlay {
                isSearchFocused = true
            }
        }
        .onAppear {
            if !isGlobalOverlay {
                isSearchFocused = true
            }
        }
        .alert("清空搜索历史", isPresented: $showClearHistoryConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { appState.clearSearchHistory() }
        } message: {
            Text("确定清空全部搜索记录吗？")
        }
    }

    private var searchHeader: some View {
        VStack(spacing: 12) {
            if !isGlobalOverlay {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索歌曲、歌手、专辑或歌单", text: $appState.searchQuery)
                            .textFieldStyle(.plain)
                            .focused($isSearchFocused)
                            .onSubmit {
                                Task { await appState.performSearch() }
                            }
                        if !appState.searchQuery.isEmpty {
                            Button(action: { appState.searchQuery = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.whaleContent)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .whaleGlassCapsule(interactive: true)

                    Button("搜索") {
                        Task { await appState.performSearch() }
                    }
                    .buttonStyle(.whalePrimary)
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled(appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            HStack(spacing: 12) {
                WhaleSegmentedControl(
                    segments: FfiSearchType.allCases.map {
                        WhaleSegment($0.displayName, symbolName: $0.symbolName)
                    },
                    selection: $appState.searchType,
                    value: { segment in
                        FfiSearchType.allCases.first { $0.displayName == segment.id } ?? .music
                    },
                    accessibilityLabel: "搜索类型"
                )
                // 保持分类胶囊始终单行完整展示，不被右侧摘要文本挤压折行
                .fixedSize()
                .layoutPriority(2)
                .onChange(of: appState.searchType) { _, _ in
                    if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await appState.performSearch() }
                    }
                }

                Menu {
                    Button {
                        appState.searchSortSource = nil
                        rerunIfNeeded()
                    } label: {
                        if appState.searchSortSource == nil {
                            Label("默认排序", systemImage: "checkmark")
                        } else {
                            Text("默认排序")
                        }
                    }
                    ForEach(appState.enabledBuiltinPlatforms) { platform in
                        Button {
                            appState.searchSortSource = platform.id
                            rerunIfNeeded()
                        } label: {
                            if appState.searchSortSource == platform.id {
                                Label("\(platform.name)优先", systemImage: "checkmark")
                            } else {
                                Text("\(platform.name)优先")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if let sortId = appState.searchSortSource {
                            PlatformBadgeView(platformId: sortId, size: 16)
                        }
                        Text(sortLabel)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .layoutPriority(1)

                Spacer(minLength: 4)

                if !appState.searchSummary.isEmpty {
                    Text(appState.searchSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if isGlobalOverlay {
                    Button("搜索") {
                        Task { await appState.performSearch() }
                    }
                    .buttonStyle(.whalePrimary(compact: true))
                    .fixedSize()
                    .layoutPriority(1)
                    .disabled(appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("返回页面 (Esc)") {
                        appState.dismissGlobalSearch()
                    }
                    .buttonStyle(.whaleSecondary(compact: true))
                    .fixedSize()
                    .layoutPriority(1)
                }
            }
        }
    }

    private var sortLabel: String {
        guard let sortId = appState.searchSortSource else { return "默认排序" }
        return "\(appState.pluginName(for: sortId))优先"
    }

    private func rerunIfNeeded() {
        if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task { await appState.performSearch() }
        }
    }

    // MARK: - History
    private var historySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if appState.searchHistory.isEmpty {
                ContentUnavailableView(
                    "输入关键词开始搜索",
                    systemImage: "magnifyingglass",
                    description: Text(
                        appState.enabledPlugins.isEmpty
                            ? "请先在「设置 › 音源中心」安装并启用至少一个音源插件"
                            : "输入关键词后自动合并全部已启用音源的结果并去重"
                    )
                )
                .padding(32)
                .frame(maxWidth: .infinity)
                .whaleGlassCard()
            } else {
                HStack {
                    Text("搜索历史")
                        .font(.headline)
                    Spacer()
                    // Irreversible: clearing the history cannot be undone, so it is destructive
                    // (the alert already asks for confirmation).
                    Button("清空历史", role: .destructive) { showClearHistoryConfirm = true }
                        .buttonStyle(.whaleTool)
                        .font(.caption)
                }

                FlowLayout(spacing: 8) {
                    ForEach(appState.searchHistory, id: \.self) { keyword in
                        Button {
                            appState.searchQuery = keyword
                            Task { await appState.performSearch() }
                        } label: {
                            Text(keyword)
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(WhaleTheme.accentSoft, in: Capsule())
                                .foregroundStyle(WhaleTheme.accentColor)
                        }
                        .buttonStyle(.whaleContent)
                    }
                }
                .padding(14)
                .whaleGlassCard()
            }
        }
    }

    // MARK: - Results
    @ViewBuilder
    private var resultsContent: some View {
        switch appState.searchType {
        case .music:
            if appState.searchTracks.isEmpty {
                emptySearchState
            } else {
                LazyVStack(spacing: 4) {
                    ForEach(Array(appState.searchTracks.enumerated()), id: \.element.uid) { idx, track in
                        TrackRowView(track: track, index: idx, appState: appState) {
                            appState.playTrack(track, inList: appState.searchTracks)
                        }
                    }
                }
                .padding(12)
                .whaleGlassCard()
            }

        case .artist:
            if appState.searchArtists.isEmpty {
                emptySearchState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
                    ForEach(appState.searchArtists) { artist in
                        Button {
                            appState.openArtist(artist)
                        } label: {
                            VStack(spacing: 8) {
                                TrackArtworkView(urlString: artist.avatarUrl, size: 110, cornerRadius: 55)
                                Text(artist.name)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text("\(appState.pluginName(for: artist.pluginId))\(artist.worksNum.map { " · \($0) 作品" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity)
                            .whaleGlassCard(interactive: true)
                        }
                        .buttonStyle(.whaleContent)
                    }
                }
            }

        case .album:
            if appState.searchAlbums.isEmpty {
                emptySearchState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 14)], spacing: 14) {
                    ForEach(appState.searchAlbums) { album in
                        Button {
                            appState.openAlbum(album)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                TrackArtworkView(
                                    urlString: album.artworkUrl,
                                    size: 160,
                                    cornerRadius: WhaleRadius.innerControl
                                )
                                Text(album.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text("\(album.artist ?? "未知歌手") · \(album.date ?? appState.pluginName(for: album.pluginId))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(12)
                            .whaleGlassCard(interactive: true)
                        }
                        .buttonStyle(.whaleContent)
                    }
                }
            }

        case .sheet:
            if appState.searchSheets.isEmpty {
                emptySearchState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 14)], spacing: 14) {
                    ForEach(appState.searchSheets) { sheet in
                        Button {
                            appState.openMusicSheet(sheet)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                TrackArtworkView(
                                    urlString: sheet.coverUrl,
                                    size: 160,
                                    cornerRadius: WhaleRadius.innerControl
                                )
                                Text(sheet.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                    .frame(height: 38, alignment: .top)
                                Text(sheet.artist ?? appState.pluginName(for: sheet.pluginId))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(12)
                            .whaleGlassCard(interactive: true)
                        }
                        .buttonStyle(.whaleContent)
                    }
                }
            }
        }
    }

    private var emptySearchState: some View {
        ContentUnavailableView(
            "暂无匹配结果",
            systemImage: "magnifyingglass",
            description: Text(
                appState.enabledPlugins.isEmpty
                    ? "请先在「设置 › 音源中心」安装并启用至少一个音源插件"
                    : "尝试更换关键词，或切换搜索类型"
            )
        )
        .padding(32)
        .frame(maxWidth: .infinity)
        .whaleGlassCard()
    }
}

/// Wrapping layout for history chips; `Layout` keeps chips flowing without fixed columns.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + spacing
                maxRowWidth = max(maxRowWidth, rowWidth)
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += (rowWidth > 0 ? spacing : 0) + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalHeight += rowHeight
        maxRowWidth = max(maxRowWidth, rowWidth)
        return CGSize(width: maxRowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
