import SwiftUI
import WhaleCoreBindings

/// Displays plugin-driven Top Lists and Recommended Music Sheets with tag filtering and drill-down tracklists.
struct DiscoverView: View {
    @Bindable var appState: AppState
    @State private var mode: DiscoverMode = .topLists

    enum DiscoverMode: String, CaseIterable, Identifiable {
        case topLists = "排行榜"
        case recommendSheets = "推荐歌单"
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerControls

                if appState.enabledPlugins.isEmpty {
                    emptyPluginsCard
                } else if appState.isLoadingDiscover {
                    ProgressView("正在加载发现内容…")
                        .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    switch mode {
                    case .topLists:
                        topListsSection
                    case .recommendSheets:
                        recommendSheetsSection
                    }
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
        .navigationTitle("发现")
        .task {
            if appState.topListGroups.isEmpty && appState.recommendSheets.isEmpty && !appState.enabledPlugins.isEmpty {
                await appState.loadDiscoverForPlugin(appState.selectedDiscoverPluginId)
            }
        }
        .sheet(item: $appState.openedSheetDetail) { sheet in
            sheetDetailModal(sheet)
        }
    }

    private var headerControls: some View {
        HStack(spacing: 12) {
            Picker("维度", selection: $mode) {
                ForEach(DiscoverMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)

            Spacer()

            if !appState.enabledPlugins.isEmpty {
                Picker("音源", selection: Binding(
                    get: { appState.selectedDiscoverPluginId ?? appState.enabledPlugins.first?.id ?? "" },
                    set: { newId in
                        appState.selectedDiscoverPluginId = newId
                        Task { await appState.loadDiscoverForPlugin(newId) }
                    }
                )) {
                    ForEach(appState.enabledPlugins) { plugin in
                        Text(plugin.name).tag(plugin.id)
                    }
                }
                .frame(width: 190)

                Button(action: {
                    Task { await appState.loadDiscoverForPlugin(appState.selectedDiscoverPluginId) }
                }) {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var emptyPluginsCard: some View {
        VStack(spacing: 16) {
            WhaleAppIconView(size: 64)
            ContentUnavailableView(
                "尚未启用任何音源",
                systemImage: "puzzlepiece.extension",
                description: Text("WhaleMusic 为纯工具空壳，请前往「设置 › 音源中心」导入兼容 MusicFree 协议的 .js 音源或订阅链接。")
            )
            Button("前往设置与音源") {
                appState.openSettings(tab: .plugins)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .whaleGlassCard()
    }

    private var topListsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !appState.selectedTopListTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(appState.selectedTopListTitle ?? "榜单详情")
                            .font(.headline)
                        Spacer()
                        Button("播放全部") {
                            if let first = appState.selectedTopListTracks.first {
                                appState.playTrack(first, inList: appState.selectedTopListTracks)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("全部下载") {
                            appState.enqueueDownload(tracks: appState.selectedTopListTracks)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("返回榜单") {
                            appState.selectedTopListTracks = []
                            appState.selectedTopListTitle = nil
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }

                    ForEach(Array(appState.selectedTopListTracks.enumerated()), id: \.element.uid) { idx, track in
                        TrackRowView(track: track, index: idx, appState: appState) {
                            appState.playTrack(track, inList: appState.selectedTopListTracks)
                        }
                    }
                }
                .padding(16)
                .whaleGlassCard()
            } else if appState.topListGroups.isEmpty {
                ContentUnavailableView("该音源暂未提供排行榜", systemImage: "chart.bar")
                    .padding(28)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
            } else {
                ForEach(appState.topListGroups) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(group.title)
                            .font(.title3.bold())

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 14)], spacing: 14) {
                            ForEach(group.items) { item in
                                Button(action: {
                                    Task { await appState.loadTopListDetail(item: item) }
                                }) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        TrackArtworkView(urlString: item.coverUrl, size: 165, cornerRadius: WhaleRadius.innerControl)
                                            .frame(maxWidth: .infinity)
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        if let desc = item.description, !desc.isEmpty {
                                            Text(desc)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(12)
                                    .whaleGlassCard(cornerRadius: WhaleRadius.windowCard, interactive: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private var recommendSheetsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !appState.recommendTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        tagChip(title: "全部", id: nil)
                        ForEach(appState.recommendTags) { tag in
                            tagChip(title: tag.title, id: tag.id)
                        }
                    }
                }
            }

            if appState.recommendSheets.isEmpty {
                ContentUnavailableView("暂无推荐歌单", systemImage: "rectangle.stack.badge.play")
                    .padding(28)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 14)], spacing: 14) {
                    ForEach(appState.recommendSheets) { sheet in
                        Button(action: {
                            Task { await appState.openMusicSheet(sheet) }
                        }) {
                            VStack(alignment: .leading, spacing: 8) {
                                TrackArtworkView(urlString: sheet.coverUrl, size: 165, cornerRadius: WhaleRadius.innerControl)
                                    .frame(maxWidth: .infinity)
                                Text(sheet.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(sheet.artist ?? sheet.pluginId)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(12)
                            .whaleGlassCard(cornerRadius: WhaleRadius.windowCard, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func tagChip(title: String, id: String?) -> some View {
        let selected = appState.selectedTagId == id
        return Button(title) {
            Task { await appState.loadRecommendSheets(tagId: id) }
        }
        .buttonStyle(.plain)
        .font(.caption.weight(selected ? .semibold : .regular))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(selected ? WhaleTheme.accentSoft : Color.primary.opacity(0.06), in: Capsule())
        .foregroundStyle(selected ? WhaleTheme.accentColor : .primary)
    }

    private func sheetDetailModal(_ sheet: FfiMusicSheet) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                TrackArtworkView(urlString: sheet.coverUrl, size: 92, cornerRadius: WhaleRadius.innerControl)
                VStack(alignment: .leading, spacing: 6) {
                    Text(sheet.title)
                        .font(.title2.bold())
                    if let desc = sheet.description, !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 10) {
                        Button("播放全部 (\(sheet.tracks.count))") {
                            if let first = sheet.tracks.first {
                                appState.playTrack(first, inList: sheet.tracks)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(sheet.tracks.isEmpty)

                        Button("全部下载") {
                            appState.enqueueDownload(tracks: sheet.tracks)
                        }
                        .buttonStyle(.bordered)
                        .disabled(sheet.tracks.isEmpty)
                    }
                }
                Spacer()
                Button("关闭") {
                    appState.openedSheetDetail = nil
                }
            }

            Divider()

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(sheet.tracks.enumerated()), id: \.element.uid) { idx, track in
                        TrackRowView(track: track, index: idx, appState: appState) {
                            appState.playTrack(track, inList: sheet.tracks)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 520)
    }
}
