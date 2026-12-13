import AppKit
import ImageIO
import SwiftUI
import WhaleCoreBindings

/// 参考 Apple Music macOS 全屏播放器重构的窗口内全幅沉浸播放页：
/// - 无厚重卡片边框，采用全屏专辑封面流体模糊光晕背景与局部深色高对比文字体系；
/// - 左栏居中大封面（播放态轻缩放 + 柔和投影）、左对齐曲目信息与红心/更多、细长可拖进度条、居中音质微徽章、主播控与音量条；
/// - 右栏在「Apple Music 风格大字号流体歌词」「无框待播队列」与「纯封面居中」三种视图间丝滑切换。
struct NowPlayingView: View {
    @Bindable var appState: AppState

    enum RightPanelMode: Equatable {
        case lyrics
        case queue
        case hidden
    }

    @State private var panelMode: RightPanelMode = .lyrics
    @State private var showRemainingTime = true
    @State private var previewTime: Double?
    @State private var isPointerOverLyrics = false
    @State private var hoveredLyricIndex: Int?
    @State private var hoveredQueueIndex: Int?
    @State private var showLyricSettingsPopover = false
    @State private var showAddToPlaylistSheet = false
    @State private var showSleepTimerSheet = false
    @State private var customSleepMinutes = ""

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var lyricLevel: LyricSizeLevel { appState.lyricSizeLevel }

    /// 根据歌词字号档位映射 Apple Music 风格大字号主词/译文尺寸。
    private var lyricPrimarySize: CGFloat {
        switch lyricLevel {
        case .small: return 22
        case .medium: return 27
        case .large: return 32
        case .extraLarge: return 38
        }
    }

    private var lyricTranslationSize: CGFloat {
        switch lyricLevel {
        case .small: return 14
        case .medium: return 17
        case .large: return 20
        case .extraLarge: return 23
        }
    }

    var body: some View {
        ZStack {
            ImmersiveArtworkBackdrop(
                artworkUrl: appState.currentTrack?.artworkUrl,
                isPlaying: appState.isPlaying,
                reduceMotion: reduceMotion,
                reduceTransparency: reduceTransparency
            )
            .ignoresSafeArea()

            GeometryReader { geo in
                let compact = geo.size.width < 1040
                let horizontalPad: CGFloat = compact ? 34 : 56
                let isShowingSidePanel = panelMode != .hidden
                let leftColumnWidth: CGFloat = isShowingSidePanel
                    ? min(390, max(310, geo.size.width * 0.36))
                    : min(440, max(340, geo.size.width * 0.42))
                // 最小窗口和错误条同时出现时，给顶部导航、下方六组播控预留实际高度。
                let tight = geo.size.height < 780 || appState.playbackError != nil
                let controlsHeight: CGFloat = tight ? 376 : 430
                let errorHeight: CGFloat = appState.playbackError == nil ? 0 : 68
                let artworkSize = min(leftColumnWidth, isShowingSidePanel ? 350 : 390,
                                      max(170, geo.size.height - controlsHeight - errorHeight))

                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, horizontalPad)
                        // 为全透明标题栏区域（红黄绿交通灯）预留充足顶边距，避免顶部控制区被交通灯遮挡
                        .padding(.top, 38)
                        .padding(.bottom, 8)

                    HStack(alignment: .center, spacing: compact ? 36 : 56) {
                        if !isShowingSidePanel {
                            Spacer(minLength: 0)
                        }

                        leftPlayerColumn(width: leftColumnWidth, artworkSize: artworkSize, tight: tight)
                            .frame(width: leftColumnWidth)

                        if isShowingSidePanel {
                            rightContentStage
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .offset(x: 24))
                                )
                        }

                        if !isShowingSidePanel {
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.horizontal, horizontalPad)
                    .padding(.bottom, 26)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        // 沉浸式全屏暗调专辑光晕仅作用于播放页内部，绝不污染主窗口的浅/深色主题
        .environment(\.colorScheme, .dark)
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition), value: panelMode)
        .onAppear {
            if appState.showQueueDrawer {
                panelMode = .queue
            }
        }
        .onChange(of: appState.currentTrack?.uid) { _, _ in
            previewTime = nil
            hoveredLyricIndex = nil
        }
        .onChange(of: appState.showQueueDrawer) { _, shouldShowQueue in
            if shouldShowQueue {
                panelMode = .queue
            }
        }
        .onDisappear {
            appState.showQueueDrawer = false
        }
        .sheet(isPresented: $showSleepTimerSheet) {
            sleepTimerSheet
        }
        .sheet(isPresented: $showAddToPlaylistSheet) {
            addToPlaylistSheet
        }
    }

    // MARK: - Minimal Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                appState.showNowPlaying = false
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.11), in: Circle())
            }
            .buttonStyle(.plain)
            .help("收起沉浸播放页 (Esc)")

            Spacer()

            if appState.sleepTimerMode != .off {
                Button {
                    showSleepTimerSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "moon.zzz.fill")
                            .font(.caption2)
                        Text(
                            appState.sleepTimerMode == .waitingTrackEnd
                                ? "播完本曲关闭"
                                : WhaleFormat.remainClock(appState.sleepTimerRemainSec)
                        )
                        .font(.caption.monospacedDigit().weight(.medium))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("管理定时关闭")
            }

            if appState.currentTrack != nil {
                HStack(spacing: 6) {
                    Image(systemName: sourceStatusIcon)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(sourceStatusTint)
                    Text(sourceStatusCompactText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.white.opacity(0.10), in: Capsule())
                .allowsHitTesting(false)
            }
        }
    }

    private var sourceStatusIcon: String {
        guard let source = appState.currentSource else { return "antenna.radiowaves.left.and.right" }
        if source.isLocal { return "internaldrive" }
        if source.fallbackUsed { return "arrow.triangle.2.circlepath" }
        return "antenna.radiowaves.left.and.right"
    }

    private var sourceStatusTint: Color {
        guard let source = appState.currentSource else { return .white.opacity(0.7) }
        if source.isLocal { return .green }
        if source.fallbackUsed { return .orange }
        return .white.opacity(0.78)
    }

    private var sourceStatusCompactText: String {
        guard let source = appState.currentSource else {
            return "智能优选"
        }
        if source.isLocal {
            let sid = source.resolvedPluginId ?? ""
            if sid == "stream_cache" { return "本地缓存" }
            if sid == "local_download" { return "已下载" }
            return "本地文件"
        }
        let resolvedName = source.resolvedPluginId.map { appState.pluginName(for: $0) }
            ?? appState.currentTrack.map { appState.pluginName(for: $0.pluginId) }
            ?? ""
        if source.fallbackUsed {
            return "已替补 · \(resolvedName)"
        }
        return resolvedName.isEmpty ? "智能优选" : resolvedName
    }

    // MARK: - Left Column (Apple Music Frameless Cover & Transport)

    private func leftPlayerColumn(width: CGFloat, artworkSize: CGFloat, tight: Bool) -> some View {
        let controlsWidth = max(280, artworkSize)
        return VStack(spacing: 0) {
            Spacer(minLength: 4)

            // 专辑封面：播放态饱满展示，暂停态轻柔微缩并收敛阴影，还原 Apple Music 呼吸感
            TrackArtworkView(
                urlString: appState.currentTrack?.artworkUrl,
                size: artworkSize,
                cornerRadius: 16
            )
            .scaleEffect(appState.isPlaying || reduceMotion ? 1.0 : 0.91)
            .shadow(
                color: .black.opacity(appState.isPlaying ? 0.48 : 0.30),
                radius: appState.isPlaying ? 34 : 18,
                x: 0,
                y: appState.isPlaying ? 18 : 9
            )
            .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive), value: appState.isPlaying)
            .frame(width: artworkSize, height: artworkSize)

            Spacer().frame(height: tight ? 14 : 26)

            // 曲目信息与快捷红心 / 更多菜单（与封面左右严格齐边）
            metadataRow
                .frame(width: controlsWidth)

            if let error = appState.playbackError {
                playbackErrorStrip(error)
                    .frame(width: controlsWidth)
                    .padding(.top, 10)
            }

            Spacer().frame(height: tight ? 10 : 18)

            // 细长可拖进度条 + 起止时间 + Apple Music 风格居中音质微徽章
            scrubberBlock
                .frame(width: controlsWidth)

            Spacer().frame(height: tight ? 10 : 20)

            // 居中主播控按钮组
            transportControls
                .frame(width: controlsWidth)

            Spacer().frame(height: tight ? 12 : 22)

            // 细长音量条
            volumeControl
                .frame(width: controlsWidth)

            Spacer().frame(height: tight ? 10 : 20)

            // 底部轻量功能切换栏（歌词 / 待播队列 / 定时 / 词设置）
            bottomUtilityBar
                .frame(width: controlsWidth)

            Spacer(minLength: 4)
        }
        .frame(width: width)
    }

    private var metadataRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(appState.currentTrack?.title ?? "暂无播放曲目")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .help(appState.currentTrack?.title ?? "")

                if let track = appState.currentTrack {
                    let artists = AppState.parsedArtists(of: track)
                    // 两处菜单都交由路由成功后再收起播放器，查找失败仍留在当前页。
                    Menu {
                        ForEach(artists, id: \.self) { artist in
                            Button {
                                Task { await appState.openArtistForCurrentTrack(explicitName: artist.name) }
                            } label: {
                                Label("查看歌手：\(artist.name)", systemImage: "person")
                            }
                        }
                        if let album = track.album, !album.trimmingCharacters(in: .whitespaces).isEmpty {
                            Button {
                                Task { await appState.openAlbumForCurrentTrack() }
                            } label: {
                                Label("查看专辑：\(album)", systemImage: "opticaldisc")
                            }
                        }
                    } label: {
                        Text(trackSubtitle)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("点击跳转歌手或专辑")
                } else {
                    Text("选择一首歌曲开始聆听")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if let track = appState.currentTrack {
                Button {
                    appState.toggleFavorite(track)
                } label: {
                    Image(systemName: appState.isCurrentTrackFavorite ? "heart.fill" : "heart")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(appState.isCurrentTrackFavorite ? Color.pink : .white.opacity(0.78))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.11), in: Circle())
                }
                .buttonStyle(.plain)
                .help(appState.isCurrentTrackFavorite ? "取消喜欢" : "添加到喜欢的音乐")

                moreActionsMenu(for: track)
            }
        }
    }

    private func moreActionsMenu(for track: FfiTrack) -> some View {
        Menu {
            let artists = AppState.parsedArtists(of: track)
            if !artists.isEmpty {
                ForEach(artists, id: \.self) { artist in
                    Button {
                        Task { await appState.openArtistForCurrentTrack(explicitName: artist.name) }
                    } label: {
                        Label("查看歌手 · \(artist.name)", systemImage: "person")
                    }
                }
            }

            if let album = track.album, !album.trimmingCharacters(in: .whitespaces).isEmpty {
                Button {
                    Task { await appState.openAlbumForCurrentTrack() }
                } label: {
                    Label("查看专辑 · \(album)", systemImage: "opticaldisc")
                }
            }

            Divider()

            Button {
                showAddToPlaylistSheet = true
            } label: {
                Label("添加到歌单…", systemImage: "plus.square")
            }

            Menu {
                ForEach(FfiAudioQuality.allCases) { quality in
                    Button(downloadLabel(for: quality)) {
                        downloadCurrent(quality)
                    }
                }
            } label: {
                Label("下载（\(downloadSummary)）", systemImage: "arrow.down.circle")
            }

            Divider()

            Button {
                showSleepTimerSheet = true
            } label: {
                Label("定时关闭（\(appState.sleepTimerSummary)）", systemImage: "moon.zzz")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.84))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.11), in: Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多操作")
    }

    private func playbackErrorStrip(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(error)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(2)
            Spacer(minLength: 4)
            if appState.currentTrack != nil {
                Button("重试") {
                    appState.retryCurrentTrack()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(.white.opacity(0.18), in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var scrubberBlock: some View {
        VStack(spacing: 8) {
            // 拖动期间两端时间共享预览值，松手才向播放器提交定位。
            let displayedTime = previewTime ?? appState.currentTimeSec
            AppleMusicScrubber(
                value: appState.currentTimeSec,
                duration: max(1, appState.durationSec),
                isEnabled: appState.currentTrack != nil,
                onPreview: { previewTime = $0 },
                onSeek: { target in
                    appState.seek(to: target)
                }
            )
            .id(appState.currentTrack?.uid)
            .onDisappear { previewTime = nil }

            HStack(alignment: .center) {
                Text(WhaleFormat.duration(displayedTime))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(minWidth: 44, alignment: .leading)

                Spacer()

                // 居中的音质微徽章（仿 Apple Music 进度条中部的「无损」徽标），点击直接切换音质
                qualityBadgeMenu

                Spacer()

                Button {
                    showRemainingTime.toggle()
                } label: {
                    let remaining = max(0, appState.durationSec - displayedTime)
                    Text(showRemainingTime ? "-\(WhaleFormat.duration(remaining))" : WhaleFormat.duration(appState.durationSec))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(minWidth: 44, alignment: .trailing)
                }
                .buttonStyle(.plain)
                .help("点击切换剩余时长与总时长")
            }
        }
    }

    private var qualityBadgeMenu: some View {
        Menu {
            // 缓存仍关联平台曲目，只有独立本地文件没有可切换的音源。
            if appState.currentTrack?.pluginId == "local" {
                Text("本地文件（原音质）")
            } else if appState.availableQualities.isEmpty {
                Text(appState.currentSource == nil ? "正在识别当前音源音质…" : "暂无可切换音质")
            } else {
                ForEach(appState.availableQualities) { option in
                    Button {
                        appState.switchPlaybackQuality(option)
                    } label: {
                        if appState.currentSource?.resolvedQualityId == option.id {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            }
        } label: {
            // 可选列表的首项仅代表能力，实际档位以本次解析结果为准。
            let qualitySymbol = appState.currentSource?.qualitySymbolName ?? "waveform"
            let labelText = appState.currentSource?.resolvedQualityLabel ?? "自动音质"
            HStack(spacing: 4) {
                Image(systemName: qualitySymbol)
                    .font(.system(size: 9.5, weight: .bold))
                Text(labelText)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.84))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换播放音质")
    }

    private var transportControls: some View {
        HStack(spacing: 0) {
            Button {
                appState.cycleLoopMode()
            } label: {
                Image(systemName: appState.loopMode.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(
                        appState.loopMode == .sequence
                            ? .white.opacity(0.55)
                            : .white
                    )
                    .frame(width: 34, height: 34)
                    .background(
                        appState.loopMode == .sequence ? Color.clear : Color.white.opacity(0.14),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .help("循环模式：\(appState.loopMode.title)")

            Spacer()

            Button {
                appState.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(appState.queue.isEmpty ? 0.35 : 0.94))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(appState.queue.isEmpty)
            .help("上一首 (⌘←)")

            Spacer().frame(width: 14)

            Button {
                appState.togglePlayPause()
            } label: {
                ZStack {
                    if appState.isLoadingTrack || appState.isBuffering {
                        ProgressView()
                            .controlSize(.regular)
                            .tint(.white)
                    } else {
                        Image(systemName: appState.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: appState.isPlaying ? 0 : 2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 58, height: 58)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(appState.currentTrack == nil && appState.queue.isEmpty)
            .help(appState.wantsPlayback ? "暂停（空格键）" : "播放（空格键）")

            Spacer().frame(width: 14)

            Button {
                appState.playNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(appState.queue.isEmpty ? 0.35 : 0.94))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(appState.queue.isEmpty)
            .help("下一首 (⌘→)")

            Spacer()

            Button {
                appState.desktopLyricsEnabled.toggle()
            } label: {
                Image(systemName: "captions.bubble")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(appState.desktopLyricsEnabled ? .white : .white.opacity(0.55))
                    .frame(width: 34, height: 34)
                    .background(
                        appState.desktopLyricsEnabled ? Color.white.opacity(0.14) : Color.clear,
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .help(appState.desktopLyricsEnabled ? "关闭桌面歌词" : "开启桌面歌词")
        }
    }

    private var volumeControl: some View {
        HStack(spacing: 10) {
            Button {
                appState.audioPlayer.volume = 0
            } label: {
                Image(systemName: appState.audioPlayer.volume <= 0.001 ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .help("静音")

            AppleMusicScrubber(
                value: Double(appState.audioPlayer.volume),
                duration: 1.0,
                isEnabled: true,
                liveUpdate: true,
                onSeek: { newVol in
                    appState.audioPlayer.volume = Float(min(1.0, max(0.0, newVol)))
                }
            )

            Button {
                appState.audioPlayer.volume = 1.0
            } label: {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 18)
            }
            .buttonStyle(.plain)
            .help("最大音量")
        }
    }

    private var bottomUtilityBar: some View {
        HStack(spacing: 22) {
            utilityToggleButton(
                systemImage: panelMode == .lyrics ? "quote.bubble.fill" : "quote.bubble",
                isActive: panelMode == .lyrics,
                help: panelMode == .lyrics ? "隐藏歌词" : "显示同步歌词"
            ) {
                panelMode = panelMode == .lyrics ? .hidden : .lyrics
            }

            utilityToggleButton(
                systemImage: "list.bullet",
                isActive: panelMode == .queue,
                help: panelMode == .queue ? "隐藏待播队列" : "待播队列（\(appState.queue.count)）"
            ) {
                panelMode = panelMode == .queue ? .hidden : .queue
            }

            utilityToggleButton(
                systemImage: "moon.zzz",
                isActive: appState.sleepTimerMode != .off,
                help: "定时关闭（\(appState.sleepTimerSummary)）"
            ) {
                showSleepTimerSheet = true
            }

            Button {
                showLyricSettingsPopover.toggle()
            } label: {
                Image(systemName: "textformat.size")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(showLyricSettingsPopover ? .white : .white.opacity(0.62))
                    .frame(width: 34, height: 34)
                    .background(
                        showLyricSettingsPopover ? Color.white.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .help("歌词显示与同步设置")
            .popover(isPresented: $showLyricSettingsPopover, arrowEdge: .top) {
                lyricSettingsPopoverContent
            }
        }
    }

    private func utilityToggleButton(
        systemImage: String,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? .white : .white.opacity(0.62))
                .frame(width: 34, height: 34)
                .background(
                    isActive ? Color.white.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Right Stage (Fluid Apple Music Lyrics / Frameless Up Next Queue)

    @ViewBuilder
    private var rightContentStage: some View {
        switch panelMode {
        case .lyrics:
            fluidLyricsStage
        case .queue:
            framelessQueueStage
        case .hidden:
            EmptyView()
        }
    }

    private var fluidLyricsStage: some View {
        ZStack(alignment: .bottomTrailing) {
            if let lines = appState.lyrics?.lines, !lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            Spacer().frame(height: 96)

                            ForEach(lines.indices, id: \.self) { index in
                                let line = lines[index]
                                let activeIdx = appState.activeLyricIndex ?? -1
                                let isActive = index == activeIdx
                                let distance = abs(index - activeIdx)
                                let isHovered = hoveredLyricIndex == index

                                // 鼠标移出歌词区且未启用「减弱动态」时对远离行施加极轻微景深虚化；移入即刻全部清晰
                                let blurRadius: CGFloat = {
                                    if isActive || isPointerOverLyrics || reduceMotion || activeIdx < 0 {
                                        return 0
                                    }
                                    if distance <= 1 { return 0.45 }
                                    if distance == 2 { return 0.9 }
                                    return 1.35
                                }()

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(line.text)
                                        .font(.system(
                                            size: lyricPrimarySize,
                                            weight: .bold,
                                            design: .rounded
                                        ))
                                        .foregroundStyle(
                                            isActive
                                                ? .white
                                                : .white.opacity(isHovered ? 0.80 : 0.34)
                                        )
                                        .shadow(
                                            color: isActive ? .white.opacity(0.18) : .clear,
                                            radius: isActive ? 10 : 0
                                        )

                                    if appState.showTranslation, let tr = line.translation, !tr.isEmpty {
                                        Text(tr)
                                            .font(.system(
                                                size: lyricTranslationSize,
                                                weight: .semibold,
                                                design: .rounded
                                            ))
                                            .foregroundStyle(
                                                isActive
                                                    ? .white.opacity(0.76)
                                                    : .white.opacity(isHovered ? 0.56 : 0.24)
                                            )
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(.white.opacity(isHovered ? 0.09 : 0))
                                )
                                .scaleEffect(
                                    isActive || reduceMotion ? 1.0 : (isHovered ? 0.985 : 0.955),
                                    anchor: .leading
                                )
                                .blur(radius: blurRadius)
                                .animation(
                                    WhaleTheme.motion(reduceMotion, .easeOut(duration: 0.28)),
                                    value: isActive
                                )
                                .animation(.easeOut(duration: 0.16), value: isHovered)
                                .contentShape(Rectangle())
                                .id(index)
                                .onHover { inside in
                                    hoveredLyricIndex = inside ? index : (hoveredLyricIndex == index ? nil : hoveredLyricIndex)
                                }
                                .onTapGesture {
                                    // 反向扣除单曲偏移，120 毫秒高亮预读只用于视觉同步。
                                    let target = max(0, (Double(line.timeMs) - Double(appState.lyricOffsetMs)) / 1000)
                                    appState.seek(to: appState.durationSec > 0 ? min(target, appState.durationSec) : target)
                                }
                            }

                            Spacer().frame(height: 180)
                        }
                        .padding(.trailing, 18)
                    }
                    // 上下羽化渐变遮罩，让歌词如浮于专辑光晕之中
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.11),
                                .init(color: .black, location: 0.84),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onHover { inside in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isPointerOverLyrics = inside
                        }
                    }
                    .onAppear {
                        if let idx = appState.activeLyricIndex {
                            proxy.scrollTo(idx, anchor: UnitPoint(x: 0.5, y: 0.36))
                        }
                    }
                    .onChange(of: appState.activeLyricIndex) { _, newIndex in
                        guard let newIndex else { return }
                        withAnimation(WhaleTheme.motion(reduceMotion, .spring(response: 0.52, dampingFraction: 0.92))) {
                            proxy.scrollTo(newIndex, anchor: UnitPoint(x: 0.5, y: 0.36))
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.white.opacity(0.32))
                    Text("当前歌曲暂无同步歌词")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.76))
                    Text(appState.currentTrack == nil ? "播放一首歌曲以查看同步歌词" : "当前音源未提供时间轴歌词")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.46))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // 歌词区右下角极简双语切换快捷胶囊（仅当当前曲目包含翻译歌词时显示）
            if appState.lyrics?.translationLrc != nil
                || appState.lyrics?.lines.contains(where: { $0.translation != nil }) == true {
                Button {
                    appState.setShowTranslation(!appState.showTranslation)
                } label: {
                    Text("译")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(appState.showTranslation ? .black : .white.opacity(0.84))
                        .frame(width: 30, height: 30)
                        .background(
                            appState.showTranslation ? Color.white.opacity(0.92) : Color.white.opacity(0.14),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .help(appState.showTranslation ? "隐藏双语翻译" : "显示双语翻译")
                .padding(.trailing, 8)
                .padding(.bottom, 6)
            }
        }
    }

    private var framelessQueueStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("待播队列")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                    Text("共 \(appState.queue.count) 首歌曲 · 点击任意曲目立即播放")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }

                Spacer()

                Button("清空", role: .destructive) {
                    appState.clearQueue()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(appState.queue.isEmpty ? 0.3 : 0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.white.opacity(0.12), in: Capsule())
                .buttonStyle(.plain)
                .disabled(appState.queue.isEmpty)
            }
            .padding(.top, 12)

            if appState.queue.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(.white.opacity(0.32))
                    Text("当前待播队列为空")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        // 索引和元素共用同一快照，避免每次悬停都复制整个队列。
                        let queue = appState.queue
                        ForEach(queue.indices, id: \.self) { idx in
                            let item = queue[idx]
                            let isCurrent = idx == appState.currentIndex
                            let isHovered = hoveredQueueIndex == idx
                            HStack(spacing: 12) {
                                TrackArtworkView(
                                    urlString: item.artworkUrl,
                                    size: 40,
                                    cornerRadius: 8
                                )

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        if isCurrent {
                                            Image(systemName: "waveform")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                        Text(item.title)
                                            .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                    }
                                    Text(item.artist)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.58))
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                if isHovered {
                                    Button {
                                        appState.removeFromQueue(at: idx)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white.opacity(0.75))
                                            .frame(width: 24, height: 24)
                                            .background(.white.opacity(0.14), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("从队列中移除")
                                } else {
                                    Text(WhaleFormat.duration(item.durationSec))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(
                                        isCurrent
                                            ? Color.white.opacity(0.16)
                                            : (isHovered ? Color.white.opacity(0.08) : Color.clear)
                                    )
                            )
                            .contentShape(Rectangle())
                            .onHover { inside in
                                hoveredQueueIndex = inside ? idx : (hoveredQueueIndex == idx ? nil : hoveredQueueIndex)
                            }
                            .onTapGesture {
                                appState.playAtQueueIndex(idx)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(.leading, 4)
    }

    // MARK: - Lyric Settings Popover

    private var lyricSettingsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("歌词设置")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词大小")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(lyricLevel.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                WhaleSegmentedControl(
                    segments: LyricSizeLevel.allCases.map {
                        WhaleSegment($0.title, symbolName: $0.symbolName)
                    },
                    selection: Binding(
                        get: { appState.lyricSizeLevel },
                        set: { appState.setLyricSizeLevel($0) }
                    ),
                    value: { segment in
                        LyricSizeLevel.allCases.first { $0.title == segment.id } ?? .medium
                    },
                    accessibilityLabel: "歌词大小"
                )
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("双语翻译歌词")
                        .font(.subheadline.weight(.medium))
                    Text("在原词下方同步展示译文")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { appState.showTranslation },
                    set: { appState.setShowTranslation($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("歌词快慢调节")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("点中间重置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Button("慢0.5s") { appState.adjustLyricOffset(deltaMs: -500) }
                    Button("-0.1s") { appState.adjustLyricOffset(deltaMs: -100) }
                    Button(appState.lyricOffsetLabel) {
                        appState.resetLyricOffset()
                        appState.showToast("已重置歌词同步偏移")
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(appState.lyricOffsetMs == 0 ? Color.primary : WhaleTheme.accentColor)
                    Button("+0.1s") { appState.adjustLyricOffset(deltaMs: 100) }
                    Button("快0.5s") { appState.adjustLyricOffset(deltaMs: 500) }
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    // MARK: - Helpers & Secondary Sheets

    private var trackSubtitle: String {
        guard let track = appState.currentTrack else { return "" }
        if let album = track.album, !album.isEmpty {
            return "\(track.artist) — \(album)"
        }
        return track.artist
    }

    private var downloadSummary: String {
        guard let uid = appState.currentTrack?.uid else { return "选择音质" }
        if let best = appState.highestDownloadedTier(for: uid) {
            return "已下载 · \(best.displayName)"
        }
        return "选择音质"
    }

    private func downloadLabel(for quality: FfiAudioQuality) -> String {
        guard let uid = appState.currentTrack?.uid else { return quality.displayName }
        switch appState.downloadState(for: uid, tier: quality) {
        case .completed:
            return "\(quality.displayName)（已下载）"
        case .active:
            return "\(quality.displayName)（下载中）"
        case .none:
            if let best = appState.highestDownloadedTier(for: uid),
               TrackListLogic.qualityRank(quality) > TrackListLogic.qualityRank(best) {
                return "\(quality.displayName)（升级）"
            }
            return quality.displayName
        }
    }

    private func downloadCurrent(_ quality: FfiAudioQuality) {
        guard let track = appState.currentTrack else { return }
        switch appState.downloadState(for: track.uid, tier: quality) {
        case .completed:
            appState.showToast("当前歌曲已下载「\(quality.displayName)」版本")
        case .active:
            appState.showToast("「\(quality.displayName)」已在下载队列中")
        case .none:
            let best = appState.highestDownloadedTier(for: track.uid)
            let isUpgrade = best.map {
                TrackListLogic.qualityRank(quality) > TrackListLogic.qualityRank($0)
            } ?? false
            appState.enqueueDownload(tracks: [track], quality: quality)
            if isUpgrade {
                appState.showToast("开始升级下载（\(quality.displayName)），完成后自动替换低音质版本")
            }
        }
    }

    private var addToPlaylistSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加到歌单")
                .font(.headline)
            if appState.customPlaylists.isEmpty {
                VStack(spacing: 6) {
                    Text("暂无自定义歌单")
                        .font(.body.weight(.medium))
                    Text("请先在「歌单」页新建歌单后再收藏曲目")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
            } else {
                List(appState.customPlaylists) { playlist in
                    Button {
                        if let track = appState.currentTrack {
                            appState.addTracks([track], toPlaylist: playlist)
                        }
                        showAddToPlaylistSheet = false
                    } label: {
                        HStack {
                            Image(systemName: "music.note.list")
                                .foregroundStyle(WhaleTheme.accentColor)
                            Text(playlist.name)
                            Spacer()
                            Text("\(playlist.trackCount) 首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.whaleContent)
                }
                .frame(height: 240)
            }
            HStack {
                Spacer()
                Button("关闭") { showAddToPlaylistSheet = false }
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private var sleepTimerSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("定时关闭")
                    .font(.headline)
                Spacer()
                Button("关闭") { showSleepTimerSheet = false }
                    .buttonStyle(.whaleSecondary(compact: true))
            }

            if appState.sleepTimerMode != .off {
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .foregroundStyle(WhaleTheme.accentColor)
                    Text(
                        appState.sleepTimerMode == .waitingTrackEnd
                            ? "倒计时已结束，等待当前歌曲播完后关闭应用"
                            : (appState.sleepTimerFinishTrack
                                ? "剩余 \(WhaleFormat.remainClock(appState.sleepTimerRemainSec)) · 播完当前歌曲后关闭"
                                : "剩余 \(WhaleFormat.remainClock(appState.sleepTimerRemainSec)) 后关闭应用")
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(WhaleTheme.accentColor)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WhaleTheme.accentSoft, in: RoundedRectangle(cornerRadius: WhaleRadius.innerControl))
            }

            VStack(spacing: 0) {
                ForEach([0, 15, 30, 45, 60], id: \.self) { preset in
                    Button {
                        if preset == 0 {
                            appState.cancelSleepTimer()
                        } else {
                            appState.setSleepTimerMinutes(preset)
                        }
                        showSleepTimerSheet = false
                    } label: {
                        HStack {
                            Text(preset == 0 ? "关闭定时" : "\(preset) 分钟后关闭")
                                .font(.body.weight(.medium))
                            Spacer()
                            if preset > 0,
                               appState.sleepTimerMode != .off,
                               appState.sleepTimerSelectedMin == preset {
                                Text(
                                    appState.sleepTimerMode == .waitingTrackEnd
                                        ? "等待播完"
                                        : "剩余 \(WhaleFormat.remainClock(appState.sleepTimerRemainSec))"
                                )
                                .font(.caption)
                                .foregroundStyle(WhaleTheme.accentColor)
                            }
                            if (preset == 0 && appState.sleepTimerMode == .off)
                                || (preset > 0 && appState.sleepTimerMode != .off && appState.sleepTimerSelectedMin == preset) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(WhaleTheme.accentColor)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.whaleContent)
                    if preset != 60 { Divider().padding(.leading, 14) }
                }
            }
            .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("播完当前歌曲后关闭")
                        .font(.subheadline.weight(.medium))
                    Text("定时结束时若正在播歌，播完当前歌曲后再关闭应用")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { appState.sleepTimerFinishTrack },
                    set: { appState.setSleepTimerFinishTrack($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            .padding(14)
            .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)

            HStack(spacing: 8) {
                Text("自定义")
                    .font(.subheadline.weight(.medium))
                TextField("时长（分钟）", text: $customSleepMinutes)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                Button("应用") {
                    guard let minutes = Int(customSleepMinutes.trimmingCharacters(in: .whitespaces)),
                          minutes > 0 else {
                        appState.showToast("请输入大于 0 的分钟数")
                        return
                    }
                    appState.setSleepTimerMinutes(min(minutes, 1440))
                    customSleepMinutes = ""
                    showSleepTimerSheet = false
                }
                .buttonStyle(.whalePrimary(compact: true))
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Apple Music Style Thin Fluid Scrubber

/// 仿 Apple Music 细长流体滑条：静止高 4pt，悬停或拖拽丝滑加粗至 7pt，支持点击跳转与连续拖拽。
private struct AppleMusicScrubber: View {
    let value: Double
    let duration: Double
    let isEnabled: Bool
    var liveUpdate: Bool = false
    var onPreview: ((Double?) -> Void)? = nil
    let onSeek: (Double) -> Void

    @State private var isHovered = false
    // 系统打断手势时也能自动清除预览。
    @GestureState private var dragFraction: Double?
    private var isDragging: Bool { dragFraction != nil }

    private var displayedFraction: Double {
        if let dragFraction {
            return dragFraction
        }
        guard duration > 0 else { return 0 }
        return min(1, max(0, value / duration))
    }

    var body: some View {
        GeometryReader { geo in
            let trackHeight: CGFloat = (isHovered || isDragging) ? 7 : 4
            let width = max(1, geo.size.width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.22))
                    .frame(height: trackHeight)

                Capsule()
                    .fill(.white.opacity(isHovered || isDragging ? 0.96 : 0.78))
                    .frame(width: max(trackHeight, width * displayedFraction), height: trackHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragFraction) { gesture, fraction, _ in
                        guard isEnabled else { return }
                        fraction = min(1, max(0, gesture.location.x / width))
                    }
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        let next = min(1, max(0, gesture.location.x / width))
                        // 音量条需要跟手实时生效；播放进度条在松手时定位避免高频 seek 杂音
                        if liveUpdate {
                            onSeek(next * duration)
                        }
                    }
                    .onEnded { gesture in
                        guard isEnabled else { return }
                        let finalFraction = min(1, max(0, gesture.location.x / width))
                        onSeek(finalFraction * duration)
                    }
            )
        }
        .frame(height: 16)
        .onChange(of: dragFraction) { _, fraction in
            onPreview?(fraction.map { $0 * duration })
        }
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: isDragging)
        .onHover { hovering in
            isHovered = hovering
        }
        .opacity(isEnabled ? 1 : 0.45)
    }
}

// MARK: - Immersive Fluid Artwork Backdrop

/// 参考 Apple Music macOS 全屏播放器的流体封面模糊背景：
/// - 放大高半径模糊专辑封面叠加提取主/副色径向光晕与暗色压暗渐变，确保亮色封面下白色大字歌词依旧锐利清晰；
/// - 严格响应 `accessibilityReduceTransparency`（降级为优雅深色实心渐变）与 `accessibilityReduceMotion`。
private struct ImmersiveArtworkBackdrop: View {
    let artworkUrl: String?
    let isPlaying: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool

    @State private var primaryColor: Color = WhaleTheme.accentColor
    @State private var secondaryColor: Color = Color(red: 0.10, green: 0.36, blue: 0.78)
    @State private var artworkImage: NSImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 深邃基底，防止极端白底封面泛灰
                Color(red: 0.055, green: 0.060, blue: 0.085)

                if reduceTransparency {
                    LinearGradient(
                        colors: [
                            primaryColor.opacity(0.42),
                            Color(red: 0.06, green: 0.065, blue: 0.095),
                            secondaryColor.opacity(0.32)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    if let artworkImage {
                        // 先在四分之一边长的离屏图层完成模糊，再放大到原来的覆盖范围。
                        Image(nsImage: artworkImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width / 4, height: geo.size.height / 4)
                            .clipped()
                            .blur(radius: 22 / 1.38)
                            .saturation(1.42)
                            .brightness(-0.16)
                            .opacity(0.78)
                            .drawingGroup()
                            .scaleEffect(4 * 1.38)
                    }

                    RadialGradient(
                        colors: [primaryColor.opacity(0.52), .clear],
                        center: .topLeading,
                        startRadius: 30,
                        endRadius: max(geo.size.width, geo.size.height) * 0.72
                    )

                    RadialGradient(
                        colors: [secondaryColor.opacity(0.40), .clear],
                        center: .bottomTrailing,
                        startRadius: 40,
                        endRadius: max(geo.size.width, geo.size.height) * 0.76
                    )

                    // 统一暗调压暗遮罩，兼顾光晕色彩与白色大字歌词可读性
                    LinearGradient(
                        colors: [
                            .black.opacity(0.34),
                            .black.opacity(0.24),
                            .black.opacity(0.46)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .animation(reduceMotion ? .none : .easeInOut(duration: 0.85), value: primaryColor)
        .animation(reduceMotion ? .none : .easeInOut(duration: 0.85), value: secondaryColor)
        .task(id: artworkUrl) {
            await loadBackdropArtwork()
        }
    }

    private func loadBackdropArtwork() async {
        // 仅新任务在开始时复位；旧任务取消或解码失败时不能覆盖后来的封面。
        guard !Task.isCancelled else { return }
        artworkImage = nil
        primaryColor = WhaleTheme.accentColor
        secondaryColor = Color(red: 0.10, green: 0.36, blue: 0.78)
        guard let artworkUrl, let url = URL(string: artworkUrl), !artworkUrl.isEmpty else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            try Task.checkCancellation()
            // 背景只需低分辨率缩略图，避免在主线程解码整张原图。
            let thumbnail = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 384,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }.value
            guard !Task.isCancelled, let thumbnail else { return }
            let image = NSImage(cgImage: thumbnail, size: .zero)
            let extracted = DominantColorExtractor.extractColors(from: image)
            artworkImage = image
            primaryColor = extracted.primary
            secondaryColor = extracted.secondary
        } catch {
            // 请求失败时沿用本次任务开始时的默认渐变。
            return
        }
    }
}
