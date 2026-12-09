import SwiftUI
import WhaleCoreBindings

/// Immersive Liquid Glass Now Playing sheet featuring cover-extracted radial aura,
/// bilingual scrolling lyrics with click-line-to-seek, fallback source badge + manual
/// source switcher, quality selector, and an integrated queue drawer.
struct NowPlayingView: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var isScrubbing = false
    @State private var scrubTimeSec: Double = 0

    var body: some View {
        ZStack {
            AlbumArtworkAura(artworkUrl: appState.currentTrack?.artworkUrl)

            VStack(spacing: 18) {
                headerBar

                HStack(spacing: 28) {
                    artworkAndMetadataColumn
                        .frame(minWidth: 320, maxWidth: 380)

                    lyricsColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if appState.showQueueDrawer {
                        queueDrawer
                            .frame(width: 280)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(maxHeight: .infinity)

                transportDeck
            }
            .padding(24)
        }
        .frame(minWidth: 940, minHeight: 620)
        .sheet(isPresented: $appState.showManualSwitchSheet) {
            manualSourceSwitchSheet
        }
    }

    // MARK: - Header
    private var headerBar: some View {
        HStack {
            Button(action: {
                appState.showNowPlaying = false
                dismiss()
            }) {
                Label("收起", systemImage: "chevron.down")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .whaleGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)

            Spacer()

            if let source = appState.currentSource {
                sourceStatusBadge(source)
            } else if appState.currentTrack != nil {
                noSourceStatusBadge
            }

            Button(action: {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                    appState.showQueueDrawer.toggle()
                }
            }) {
                Label("队列 (\(appState.queue.count))", systemImage: "list.bullet")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .whaleGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
        }
    }

    private func sourceStatusBadge(_ source: FfiPlayableSource) -> some View {
        HStack(spacing: 8) {
            if source.isLocal {
                Label("本地文件优先", systemImage: "internaldrive")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            } else if source.fallbackUsed {
                Label("已跨源替补 · \(source.resolvedPluginId ?? "备用源")", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            } else {
                Label("原源 · \(source.resolvedPluginId ?? appState.currentTrack?.pluginId ?? "")", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if let track = appState.currentTrack {
                Button(appState.isAutoSourceSwitch ? "自动换源" : "手动：\(appState.pluginName(for: appState.manualSourcePlatformId ?? track.pluginId))") {
                    appState.showManualSwitchSheet = true
                    Task { await appState.searchAlternativeSources(for: track) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .whaleGlassCapsule(interactive: false)
    }

    private var noSourceStatusBadge: some View {
        HStack(spacing: 8) {
            Label(
                appState.isAutoSourceSwitch ? "自动换源 · 未解析" : "手动 · \(appState.pluginName(for: appState.manualSourcePlatformId ?? ""))",
                systemImage: "antenna.radiowaves.left.and.right"
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            if let track = appState.currentTrack {
                Button(appState.isAutoSourceSwitch ? "自动换源" : "手动换源") {
                    appState.showManualSwitchSheet = true
                    Task { await appState.searchAlternativeSources(for: track) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .whaleGlassCapsule(interactive: false)
    }

    // MARK: - Artwork & Track Controls
    private var artworkAndMetadataColumn: some View {
        VStack(spacing: 18) {
            TrackArtworkView(
                urlString: appState.currentTrack?.artworkUrl,
                size: 290,
                cornerRadius: WhaleRadius.artworkLarge
            )
            .shadow(color: .black.opacity(0.32), radius: 28, x: 0, y: 14)

            VStack(spacing: 6) {
                Text(appState.currentTrack?.title ?? "未播放")
                    .font(.title2.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                Text(trackSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let error = appState.playbackError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .lineLimit(2)
                    if let track = appState.currentTrack {
                        Button("换源") {
                            appState.showManualSwitchSheet = true
                            Task { await appState.searchAlternativeSources(for: track) }
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
            }

            WhaleGlassContainer(spacing: 10) {
                HStack(spacing: 12) {
                    if let track = appState.currentTrack {
                        Button(action: { appState.toggleFavorite(track) }) {
                            Image(systemName: appState.isCurrentTrackFavorite ? "heart.fill" : "heart")
                                .foregroundStyle(appState.isCurrentTrackFavorite ? .pink : .primary)
                                .frame(width: 36, height: 36)
                                .whaleGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button(action: { appState.enqueueDownload(tracks: [track]) }) {
                            Image(systemName: "arrow.down.to.line")
                                .frame(width: 36, height: 36)
                                .whaleGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help("下载当前歌曲")
                    }

                    Menu {
                        if appState.currentSource?.isLocal == true {
                            Text("本地文件（原音质）")
                        } else if appState.availableQualities.isEmpty {
                            Text("正在识别当前音源音质…")
                        } else {
                            ForEach(appState.availableQualities) { option in
                                Button(action: { appState.switchPlaybackQuality(option) }) {
                                    if appState.currentSource?.resolvedQualityId == option.id {
                                        Label(option.label, systemImage: "checkmark")
                                    } else {
                                        Text(option.label)
                                    }
                                }
                            }
                        }
                    } label: {
                        let qualitySymbol = appState.currentSource?.qualitySymbolName
                            ?? appState.availableQualities.first?.qualitySymbolName
                            ?? "waveform.circle"
                        let qualityTint = appState.currentSource?.qualityTintColor
                            ?? appState.availableQualities.first?.qualityTintColor
                            ?? .secondary
                        HStack(spacing: 5) {
                            Image(systemName: qualitySymbol)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(qualityTint)
                            Text(appState.currentSource?.resolvedQualityLabel ?? appState.availableQualities.first?.label ?? "自动音质")
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .whaleGlassCapsule(interactive: true)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
        .padding(20)
        .whaleGlassCard(cornerRadius: WhaleRadius.windowCard)
    }

    private var trackSubtitle: String {
        guard let track = appState.currentTrack else { return "" }
        if let album = track.album, !album.isEmpty {
            return "\(track.artist) · \(album)"
        }
        return track.artist
    }

    // MARK: - Bilingual Scrolling Lyrics
    private var lyricsColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("同步歌词")
                    .font(.headline)
                Spacer()
                if appState.lyrics?.translationLrc != nil || appState.lyrics?.lines.contains(where: { $0.translation != nil }) == true {
                    Toggle("显示翻译", isOn: $appState.showTranslation)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            if let lines = appState.lyrics?.lines, !lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                let isActive = index == appState.activeLyricIndex
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(line.text)
                                        .font(.system(size: isActive ? 22 : 17, weight: isActive ? .bold : .medium, design: .rounded))
                                        .foregroundStyle(isActive ? .primary : .secondary)

                                    if appState.showTranslation, let tr = line.translation, !tr.isEmpty {
                                        Text(tr)
                                            .font(.system(size: isActive ? 15 : 13, weight: .regular, design: .rounded))
                                            .foregroundStyle(isActive ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.72))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isActive ? Color.accentColor.opacity(0.18) : .clear)
                                )
                                .contentShape(Rectangle())
                                .id(index)
                                .onTapGesture {
                                    appState.seek(to: Double(line.timeMs) / 1000.0)
                                }
                            }
                        }
                        .padding(.vertical, 24)
                    }
                    .onChange(of: appState.activeLyricIndex) { _, newIndex in
                        guard let newIndex else { return }
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo(newIndex, anchor: .center)
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "暂无同步歌词",
                    systemImage: "quote.bubble",
                    description: Text(appState.currentTrack == nil ? "播放一首歌曲以查看双语歌词" : "当前音源未提供时间轴歌词")
                )
            }
        }
        .padding(20)
        .whaleGlassCard(cornerRadius: WhaleRadius.windowCard)
    }

    // MARK: - Queue Drawer
    private var queueDrawer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("播放队列")
                    .font(.headline)
                Spacer()
                Button("清空") {
                    appState.clearQueue()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(appState.queue.isEmpty)
            }

            if appState.queue.isEmpty {
                ContentUnavailableView("队列为空", systemImage: "music.note.list")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(appState.queue.enumerated()), id: \.element.uid) { idx, item in
                            let isCurrent = idx == appState.currentIndex
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                        .lineLimit(1)
                                    Text(item.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button(action: { appState.removeFromQueue(at: idx) }) {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isCurrent ? Color.accentColor.opacity(0.16) : .clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                appState.playAtQueueIndex(idx)
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .whaleGlassCard(cornerRadius: WhaleRadius.windowCard)
    }

    // MARK: - Bottom Transport Deck
    private var transportDeck: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(WhaleFormat.duration(isScrubbing ? scrubTimeSec : appState.currentTimeSec))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { isScrubbing ? scrubTimeSec : appState.currentTimeSec },
                        set: { scrubTimeSec = $0 }
                    ),
                    in: 0...max(1, appState.durationSec),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing {
                            appState.seek(to: scrubTimeSec)
                        }
                    }
                )
                .disabled(appState.currentTrack == nil)

                Text(WhaleFormat.duration(appState.durationSec))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)
            }

            HStack(spacing: 24) {
                Button(action: { appState.cycleLoopMode() }) {
                    Label(appState.loopMode.title, systemImage: appState.loopMode.symbolName)
                        .font(.caption)
                }
                .buttonStyle(.plain)

                Spacer()

                HStack(spacing: 24) {
                    Button(action: { appState.playPrevious() }) {
                        Image(systemName: "backward.fill")
                            .font(.title2)
                    }
                    .buttonStyle(.plain)

                    Button(action: { appState.togglePlayPause() }) {
                        Image(systemName: appState.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 44))
                    }
                    .buttonStyle(.plain)

                    Button(action: { appState.playNext() }) {
                        Image(systemName: "forward.fill")
                            .font(.title2)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(appState.audioPlayer.volume) },
                            set: { appState.audioPlayer.volume = Float($0) }
                        ),
                        in: 0...1
                    )
                    .frame(width: 96)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .whaleGlassCard(cornerRadius: WhaleRadius.windowCard)
    }

    // MARK: - Auto / Manual Source Switch Sheet
    private var manualSourceSwitchSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放音源切换")
                        .font(.title3.bold())
                    if let track = appState.currentTrack {
                        Text("正在检测收录「\(track.title) - \(track.artist)」的平台")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("关闭") {
                    appState.showManualSwitchSheet = false
                }
            }

            // 首项：自动换源开关，切歌自动恢复默认开启；关闭后严格使用手动所选平台
            Button(action: {
                appState.selectAutoSourceSwitch()
            }) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.title2)
                        .foregroundStyle(appState.isAutoSourceSwitch ? WhaleTheme.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动换源")
                            .font(.body.weight(.semibold))
                        Text("默认开启：原平台无完整音源时自动按匹配度跨平台替补")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if appState.isAutoSourceSwitch {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(WhaleTheme.accentColor)
                    }
                }
                .padding(12)
                .whaleGlassCard(cornerRadius: WhaleRadius.innerControl, interactive: true)
            }
            .buttonStyle(.plain)

            Text("手动换源（仅显示收录此曲目的平台）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if appState.isSearchingAlternatives {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在并发检测各平台收录情况…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if appState.matchedTrackSources.isEmpty {
                ContentUnavailableView("暂无已启用平台收录该曲目", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(appState.matchedTrackSources) { option in
                    let isSelected = !appState.isAutoSourceSwitch && appState.manualSourcePlatformId == option.pluginId
                    HStack {
                        TrackArtworkView(urlString: option.track.artworkUrl, size: 38, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(option.pluginName)
                                    .font(.body.weight(.semibold))
                                if option.isOriginal {
                                    Text("原平台")
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                } else {
                                    Text("匹配 \(option.score)%")
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(WhaleTheme.accentColor.opacity(0.15), in: Capsule())
                                }
                            }
                            Text("\(option.track.title) · \(option.track.artist)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(WhaleFormat.duration(option.track.durationSec))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button(isSelected ? "当前手动源" : "使用此源") {
                            appState.selectManualSource(option)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isSelected)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 580, height: 470)
    }
}
