import SwiftUI
import WhaleCoreBindings

/// Unified search view integrated globally across all macOS pages.
/// Every enabled source is searched; results are merged and deduplicated in
/// the Rust core, so there is no source picker.
struct SearchView: View {
    @Bindable var appState: AppState
    var isGlobalOverlay: Bool = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
                .padding(.horizontal, 24)
                .padding(.top, isGlobalOverlay ? 16 : 20)
                .padding(.bottom, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if appState.isSearching && appState.searchTracks.isEmpty
                        && appState.searchArtists.isEmpty && appState.searchAlbums.isEmpty
                        && appState.searchSheets.isEmpty {
                        ProgressView("正在聚合搜索全部音源…")
                            .frame(maxWidth: .infinity, minHeight: 260)
                    } else {
                        resultsContent

                        if appState.searchCanLoadMore {
                            HStack {
                                Spacer()
                                if appState.isSearching {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在加载更多…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Button("加载更多") {
                                        Task { await appState.performSearch(loadMore: true) }
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Spacer()
                            }
                            .padding(.top, 6)
                        }
                    }
                }
                .padding(24)
                .padding(.bottom, 86)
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
    }

    private var searchHeader: some View {
        VStack(spacing: 12) {
            if !isGlobalOverlay {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索歌曲、歌手、专辑或歌单 (⌘F)…", text: $appState.searchQuery)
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
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .whaleGlassCapsule(interactive: true)

                    Button("搜索") {
                        Task { await appState.performSearch() }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
                    .disabled(appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            HStack(spacing: 12) {
                Picker("类型", selection: $appState.searchType) {
                    ForEach(FfiSearchType.allCases) { type in
                        Text(type.displayName).tag(type)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
                .onChange(of: appState.searchType) { _, _ in
                    if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await appState.performSearch() }
                    }
                }

                Picker("排序", selection: $appState.searchSortSource) {
                    Text("默认排序").tag(String?.none)
                    ForEach(appState.enabledBuiltinPlatforms) { platform in
                        Text("\(platform.name)优先").tag(String?.some(platform.id))
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 155)
                .onChange(of: appState.searchSortSource) { _, _ in
                    if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await appState.performSearch() }
                    }
                }

                Spacer()

                // Search aggregates every enabled source with optional priority ordering.
                if !appState.searchSummary.isEmpty {
                    Text(appState.searchSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if isGlobalOverlay {
                    Button("搜索") {
                        Task { await appState.performSearch() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("返回页面 (Esc)") {
                        appState.dismissGlobalSearch()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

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
                        Button(action: {
                            Task { await appState.openArtist(artist) }
                        }) {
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
                        .buttonStyle(.plain)
                    }
                }
            }

        case .album:
            if appState.searchAlbums.isEmpty {
                emptySearchState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 14)], spacing: 14) {
                    ForEach(appState.searchAlbums) { album in
                        Button(action: {
                            Task { await appState.openAlbum(album) }
                        }) {
                            VStack(alignment: .leading, spacing: 8) {
                                TrackArtworkView(urlString: album.artworkUrl, size: 160, cornerRadius: WhaleRadius.innerControl)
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
                        .buttonStyle(.plain)
                    }
                }
            }

        case .sheet:
            if appState.searchSheets.isEmpty {
                emptySearchState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 14)], spacing: 14) {
                    ForEach(appState.searchSheets) { sheet in
                        Button(action: {
                            Task { await appState.openMusicSheet(sheet) }
                        }) {
                            VStack(alignment: .leading, spacing: 8) {
                                TrackArtworkView(urlString: sheet.coverUrl, size: 160, cornerRadius: WhaleRadius.innerControl)
                                Text(sheet.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(sheet.artist ?? sheet.pluginId)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(12)
                            .whaleGlassCard(interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var emptySearchState: some View {
        ContentUnavailableView(
            appState.searchQuery.isEmpty ? "输入关键词开始搜索" : "暂无匹配结果",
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
    }
}
