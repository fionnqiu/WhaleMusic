import SwiftUI
import WhaleCoreBindings

/// Cross-source home page.
///
/// Every enabled source contributes chart songs and recommended sheets; `whale-core` merges and
/// deduplicates them, so there is no per-source picker. Recommended sheets stay in a single
/// horizontal shelf (with mouse pagination arrows and a 「更多」 full-grid entry) so hot tracks
/// remain immediately visible above the fold.
struct DiscoverView: View {
    @Bindable var appState: AppState
    @State private var showAllSheets = false
    @State private var visibleSheetIndices: Set<Int> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Changes whenever the enabled source set changes, triggering a refetch.
    private var pluginSignature: String {
        appState.enabledBuiltinPlatforms.map(\.id).joined(separator: ",")
    }

    var body: some View {
        ZStack {
            if showAllSheets {
                allSheetsBrowser
                    .id("discover-all-sheets")
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .offset(x: 22)),
                                removal: .opacity.combined(with: .offset(x: 16))
                            )
                    )
            } else {
                mainDiscoverScroll
                    .id("discover-home")
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .offset(x: -16)),
                                removal: .opacity
                            )
                    )
            }
        }
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition), value: showAllSheets)
        .navigationTitle(showAllSheets ? "全部推荐歌单" : "发现")
        .task {
            // Skip the network round-trip when a previous session already populated the feed.
            if appState.homeFeedTracks.isEmpty && appState.homeFeedSheets.isEmpty {
                await appState.loadHomeFeed()
            }
        }
        .onChange(of: pluginSignature) { _, _ in
            Task { await appState.loadHomeFeed() }
        }
        .onChange(of: appState.homeFeedSheets.map(\.id)) { _, _ in
            // 刷新歌单后清空旧可见索引缓存，避免左右翻页按钮状态滞后
            visibleSheetIndices.removeAll()
        }
    }

    private var mainDiscoverScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if appState.enabledBuiltinPlatforms.isEmpty {
                    emptyPluginsCard
                } else if appState.isLoadingHomeFeed
                    && appState.homeFeedTracks.isEmpty
                    && appState.homeFeedSheets.isEmpty {
                    skeleton
                } else {
                    if let error = appState.homeFeedError {
                        errorCard(error)
                    }
                    sheetsSection
                    tracksSection
                }
            }
            .padding(24)
            .padding(.bottom, 96)
        }
        .refreshable {
            await appState.loadHomeFeed(fromRefresh: true)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("全源聚合")
                    .font(.title2.bold())
                Text("已合并全部已启用音源，按歌名 + 主歌手自动去重")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await appState.loadHomeFeed() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            // Inline progress replaces the detached spinner next to the button, so the status
            // sits on the control that owns the operation.
            .buttonStyle(.whaleLoading(.secondary, isLoading: appState.isLoadingHomeFeed))
            .disabled(appState.enabledBuiltinPlatforms.isEmpty || appState.isLoadingHomeFeed)
        }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 18) {
            ProgressView("正在聚合全部音源…")
                .frame(maxWidth: .infinity, minHeight: 120)

            // Placeholder rows keep the layout stable while the feed resolves.
            ForEach(0..<6, id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: WhaleRadius.artworkSmall, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 42, height: 42)
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.primary.opacity(0.07))
                            .frame(width: index.isMultiple(of: 2) ? 220 : 160, height: 12)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.primary.opacity(0.05))
                            .frame(width: 120, height: 10)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(16)
        .whaleGlassCard()
    }

    private var emptyPluginsCard: some View {
        VStack(spacing: 16) {
            WhaleAppIconView(size: 64)
            ContentUnavailableView(
                "欢迎使用 WhaleMusic",
                systemImage: "puzzlepiece.extension",
                description: Text("请在设置中启用音乐平台，查看推荐歌单和热门歌曲。落雪音源用于解析播放地址。")
            )
            Button("前往设置") {
                appState.openSettings(tab: .plugins)
            }
            .buttonStyle(.whalePrimary)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .whaleGlassCard()
    }

    private func errorCard(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(12)
        .whaleGlassCard()
    }

    // MARK: - Single-Row Horizontal Recommended Sheets + "更多" Browser

    private var sheetsSection: some View {
        let sheets = appState.homeFeedSheets
        let minVisible = visibleSheetIndices.min() ?? 0
        let maxVisible = visibleSheetIndices.max() ?? 0
        let canScrollLeft = minVisible > 0
        let canScrollRight = !sheets.isEmpty && maxVisible < sheets.count - 1

        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("推荐歌单")
                        .font(.title3.bold())

                    Spacer()

                    if !sheets.isEmpty {
                        // 鼠标用户的横向翻页箭头，与触控板自由横滑共享实时可见索引
                        HStack(spacing: 4) {
                            Button {
                                let target = max(0, minVisible - 3)
                                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                                    proxy.scrollTo(sheets[target].id, anchor: .leading)
                                }
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.whaleTool(compact: true))
                            .disabled(!canScrollLeft)
                            .help("向左翻页")

                            Button {
                                let target = min(sheets.count - 1, minVisible + 3)
                                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                                    proxy.scrollTo(sheets[target].id, anchor: .leading)
                                }
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.whaleTool(compact: true))
                            .disabled(!canScrollRight)
                            .help("向右翻页")
                        }

                        Button {
                            withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                                showAllSheets = true
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text("更多")
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                            }
                        }
                        .buttonStyle(.whaleSecondary(compact: true))
                        .help("浏览全部推荐歌单")
                    }
                }

                if sheets.isEmpty {
                    ContentUnavailableView("暂无推荐歌单", systemImage: "rectangle.stack.badge.play")
                        .padding(28)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                } else {
                    // 单行横向滚动：留出上下内边距避免卡片 hover 微放大和投影被 ScrollView 裁切
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(Array(sheets.enumerated()), id: \.element.id) { index, sheet in
                                recommendedSheetCard(sheet, fixedWidth: 176, artworkSize: 152)
                                    .id(sheet.id)
                                    .onAppear { visibleSheetIndices.insert(index) }
                                    .onDisappear { visibleSheetIndices.remove(index) }
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                    }
                    .padding(.horizontal, -4)
                    .padding(.vertical, -6)
                }
            }
        }
    }

    /// 「更多」全网格推荐歌单浏览视图：保持主窗口侧边栏与底部播控栏连续不中断。
    private var allSheetsBrowser: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Button {
                        withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                            showAllSheets = false
                        }
                    } label: {
                        Label("返回发现", systemImage: "chevron.left")
                    }
                    .buttonStyle(.whaleSecondary(compact: true))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("全部推荐歌单（\(appState.homeFeedSheets.count)）")
                            .font(.title2.bold())
                        Text("来自全部已启用音源的跨平台推荐歌单聚合")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        Task { await appState.loadHomeFeed(fromRefresh: true) }
                    } label: {
                        Label("换一批", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.whaleLoading(.secondary, isLoading: appState.isLoadingHomeFeed))
                    .disabled(appState.isLoadingHomeFeed)
                }

                if appState.homeFeedSheets.isEmpty {
                    ContentUnavailableView("暂无推荐歌单", systemImage: "rectangle.stack.badge.play")
                        .padding(32)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 182, maximum: 230), spacing: 14)], spacing: 14) {
                        ForEach(appState.homeFeedSheets) { sheet in
                            recommendedSheetCard(sheet, fixedWidth: nil, artworkSize: 162)
                        }
                    }
                }
            }
            .padding(24)
            .padding(.bottom, 96)
        }
    }

    private func recommendedSheetCard(
        _ sheet: FfiMusicSheet,
        fixedWidth: CGFloat?,
        artworkSize: CGFloat
    ) -> some View {
        Button {
            appState.openMusicSheet(sheet)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                TrackArtworkView(
                    urlString: sheet.coverUrl,
                    size: artworkSize,
                    cornerRadius: WhaleRadius.innerControl
                )
                .frame(maxWidth: .infinity)

                // 固定 2 行基准高度，保证横滑行与全网格全部歌单卡片底边严格齐平
                Text(sheet.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .frame(height: 38, alignment: .topLeading)

                Text(sheet.artist ?? appState.pluginName(for: sheet.pluginId))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(width: fixedWidth, alignment: .leading)
            .whaleGlassCard(cornerRadius: WhaleRadius.windowCard, interactive: true)
        }
        .buttonStyle(.whaleContent)
    }

    // MARK: - Hot Tracks

    private var tracksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("热门歌曲")
                    .font(.title3.bold())

                Spacer()

                if !appState.homeFeedTracks.isEmpty {
                    Button("播放全部") {
                        if let first = appState.homeFeedTracks.first {
                            appState.playTrack(first, inList: appState.homeFeedTracks)
                        }
                    }
                    .buttonStyle(.whalePrimary(compact: true))

                    Menu {
                        Button("使用默认音质下载") {
                            appState.enqueueDownload(tracks: appState.homeFeedTracks)
                        }
                        ForEach(FfiAudioQuality.allCases) { quality in
                            Button(quality.displayName) {
                                appState.enqueueDownload(tracks: appState.homeFeedTracks, quality: quality)
                            }
                        }
                    } label: {
                        Label("全部下载", systemImage: "arrow.down.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            if appState.homeFeedTracks.isEmpty {
                ContentUnavailableView(
                    "暂无可聚合的榜单歌曲",
                    systemImage: "chart.bar",
                    description: Text("已启用的平台暂时没有可用榜单，请稍后刷新。")
                )
                .padding(28)
                .frame(maxWidth: .infinity)
                .whaleGlassCard()
            } else {
                LazyVStack(spacing: 4) {
                    ForEach(Array(appState.homeFeedTracks.enumerated()), id: \.element.uid) { idx, track in
                        TrackRowView(track: track, index: idx, appState: appState) {
                            appState.playTrack(track, inList: appState.homeFeedTracks)
                        }
                        .onAppear {
                            // Reaching the last row triggers the next page, matching the
                            // HarmonyOS "scroll to bottom" continuation.
                            if !appState.homeMoreFailed, track.uid == appState.homeFeedTracks.last?.uid {
                                Task { await appState.loadMoreHomeTracks() }
                            }
                        }
                    }

                    if appState.isLoadingMoreHomeTracks {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在加载更多…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                    } else if appState.homeMoreFailed {
                        Button("重试加载热门歌曲") {
                            Task { await appState.loadMoreHomeTracks() }
                        }
                        .buttonStyle(.whaleSecondary)
                    } else if !appState.homeFeedCanLoadMore {
                        Text("已展示全部热门歌曲")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 10)
                    }
                }
                .padding(12)
                .whaleGlassCard()
            }
        }
    }
}
