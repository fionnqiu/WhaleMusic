import SwiftUI
import WhaleCoreBindings

/// Multi-source or single-plugin search view integrated globally across all macOS pages.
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
                    if appState.isSearching {
                        ProgressView("正在并发检索音源…")
                            .frame(maxWidth: .infinity, minHeight: 260)
                    } else {
                        resultsContent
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
        .sheet(item: $appState.openedSheetDetail) { sheet in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(sheet.title).font(.title3.bold())
                    Spacer()
                    Button("播放全部") {
                        if let first = sheet.tracks.first {
                            appState.playTrack(first, inList: sheet.tracks)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("关闭") { appState.openedSheetDetail = nil }
                }
                List(Array(sheet.tracks.enumerated()), id: \.element.uid) { idx, track in
                    TrackRowView(track: track, index: idx, appState: appState) {
                        appState.playTrack(track, inList: sheet.tracks)
                    }
                }
            }
            .padding(20)
            .frame(width: 640, height: 480)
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

                Spacer()

                Picker("音源范围", selection: $appState.selectedSearchPluginId) {
                    Text("全部已启用音源 (聚合)").tag(String?.none)
                    ForEach(appState.enabledPlugins) { plugin in
                        Text(plugin.name).tag(Optional(plugin.id))
                    }
                }
                .frame(width: 220)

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
                        VStack(spacing: 8) {
                            TrackArtworkView(urlString: artist.avatarUrl, size: 110, cornerRadius: 55)
                            Text(artist.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("\(artist.pluginId)\(artist.worksNum.map { " · \($0) 作品" } ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                    }
                }
            }

        case .album:
            if appState.searchAlbums.isEmpty {
                emptySearchState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), spacing: 14)], spacing: 14) {
                    ForEach(appState.searchAlbums) { album in
                        VStack(alignment: .leading, spacing: 8) {
                            TrackArtworkView(urlString: album.artworkUrl, size: 160, cornerRadius: WhaleRadius.innerControl)
                            Text(album.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("\(album.artist ?? "未知歌手") · \(album.date ?? album.pluginId)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(12)
                        .whaleGlassCard()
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
                    : "支持单曲、歌手、专辑、歌单多音源聚合搜索"
            )
        )
        .padding(32)
        .frame(maxWidth: .infinity)
        .whaleGlassCard()
    }
}
