import SwiftUI
import WhaleCoreBindings

/// Cross-source home page: every enabled source contributes its first chart's
/// songs and first recommend-sheet page. `whale-core` merges and deduplicates
/// them (songs by title + primary artist, sheets by title) so both shells show
/// the same unified feed without a per-source picker.
struct DiscoverView: View {
    @Bindable var appState: AppState

    /// Changes whenever the enabled source set changes, triggering a refetch.
    private var pluginSignature: String {
        appState.enabledPlugins.map(\.id).joined(separator: ",")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if appState.enabledPlugins.isEmpty {
                    emptyPluginsCard
                } else if appState.isLoadingHomeFeed
                    && appState.homeFeedTracks.isEmpty
                    && appState.homeFeedSheets.isEmpty {
                    ProgressView("正在聚合全部音源…")
                        .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    if let error = appState.homeFeedError {
                        errorCard(error)
                    }
                    tracksSection
                    sheetsSection
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
        .navigationTitle("发现")
        .task {
            await appState.loadHomeFeed()
        }
        .onChange(of: pluginSignature) { _, _ in
            Task { await appState.loadHomeFeed() }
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

            if appState.isLoadingHomeFeed {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                Task { await appState.loadHomeFeed() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(appState.enabledPlugins.isEmpty || appState.isLoadingHomeFeed)
        }
    }

    private var emptyPluginsCard: some View {
        VStack(spacing: 16) {
            WhaleAppIconView(size: 64)
            ContentUnavailableView(
                "尚未启用任何内置平台",
                systemImage: "puzzlepiece.extension",
                description: Text("请前往「设置 › 音源中心」恢复或启用内置平台，并可导入落雪 (LX Music) 自定义 .js 音源。")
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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("全部下载") {
                        appState.enqueueDownload(tracks: appState.homeFeedTracks)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if appState.homeFeedTracks.isEmpty {
                ContentUnavailableView(
                    "暂无可聚合的榜单歌曲",
                    systemImage: "chart.bar",
                    description: Text("当前音源未提供排行榜（LX 自定义源仅支持搜索），或上游榜单暂时不可用。")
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
                    }
                }
                .padding(12)
                .whaleGlassCard()
            }
        }
    }

    private var sheetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("推荐歌单")
                .font(.title3.bold())

            if appState.homeFeedSheets.isEmpty {
                ContentUnavailableView("暂无推荐歌单", systemImage: "rectangle.stack.badge.play")
                    .padding(28)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 14)], spacing: 14) {
                    ForEach(appState.homeFeedSheets) { sheet in
                        Button {
                            Task { await appState.openMusicSheet(sheet) }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                TrackArtworkView(urlString: sheet.coverUrl, size: 165, cornerRadius: WhaleRadius.innerControl)
                                    .frame(maxWidth: .infinity)
                                Text(sheet.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(sheet.artist ?? appState.pluginName(for: sheet.pluginId))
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
}
