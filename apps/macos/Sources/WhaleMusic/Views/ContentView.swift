import AppKit
import SwiftUI
import WhaleCoreBindings

/// Root macOS `NavigationSplitView` shell:
/// - Sidebar exposes 3 top-level destinations (`发现`, `我的曲库` with collapsible level-2 items, `设置`).
/// - Window toolbar integrates global Liquid Glass search (`⌘F`) and a standalone Downloads popover entry.
/// - Settings embeds the full Plugin/Audio-Source Hub so no extra sidebar tabs clutter navigation.
struct ContentView: View {
    @Bindable var appState: AppState
    @State private var keyMonitor: Any?
    @State private var isLibraryExpanded = true
    @FocusState private var isGlobalSearchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 205, ideal: 230, max: 270)
        } detail: {
            ZStack(alignment: .bottom) {
                detailStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: 10) {
                    if let error = appState.errorBanner {
                        errorPill(error)
                    } else if let toast = appState.toastMessage {
                        toastPill(toast)
                    }

                    FloatingPlayerBar(appState: appState)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
            .navigationTitle(currentWindowTitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    toolbarControls
                }
            }
        }
        .sheet(isPresented: $appState.showNowPlaying) {
            NowPlayingView(appState: appState)
        }
        .sheet(item: $appState.openedSheetDetail) { sheet in
            collectionDetailModal(sheet)
        }
        .onChange(of: appState.searchFieldFocusTrigger) { _, _ in
            isGlobalSearchFocused = true
        }
        .onChange(of: isGlobalSearchFocused) { _, focused in
            if focused {
                withAnimation(reduceMotion ? nil : WhaleTheme.springTransition) {
                    appState.isGlobalSearchActive = true
                }
            }
        }
        .onChange(of: appState.searchQuery) { _, newValue in
            if !newValue.isEmpty && !appState.isGlobalSearchActive {
                withAnimation(reduceMotion ? nil : WhaleTheme.springTransition) {
                    appState.isGlobalSearchActive = true
                }
            }
        }
        .onAppear {
            installKeyMonitor()
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }
    }

    private var currentWindowTitle: String {
        if appState.isGlobalSearchActive {
            let trimmed = appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "全局搜索" : "搜索：\(trimmed)"
        }
        return appState.selectedDestination.title
    }

    // MARK: - Sidebar (3 Top-Level Items + Collapsible Library Level-2)
    private var sidebar: some View {
        List(selection: Binding(
            get: { appState.selectedDestination },
            set: { nextDest in
                guard let nextDest else { return }
                withAnimation(reduceMotion ? nil : WhaleTheme.springTransition) {
                    appState.dismissGlobalSearch()
                    appState.selectedDestination = nextDest
                }
            }
        )) {
            Section("浏览") {
                Label("发现", systemImage: SidebarDestination.discover.symbolName)
                    .tag(SidebarDestination.discover)
            }

            Section {
                DisclosureGroup(isExpanded: $isLibraryExpanded) {
                    Label("喜欢的音乐", systemImage: SidebarDestination.favorites.symbolName)
                        .badge(appState.favorites.count)
                        .tag(SidebarDestination.favorites)

                    Label("歌单", systemImage: SidebarDestination.playlists.symbolName)
                        .badge(appState.playlists.count)
                        .tag(SidebarDestination.playlists)

                    Label("最近播放", systemImage: SidebarDestination.history.symbolName)
                        .tag(SidebarDestination.history)

                    Label("本地音乐", systemImage: SidebarDestination.localMusic.symbolName)
                        .badge(appState.localTracks.count)
                        .tag(SidebarDestination.localMusic)
                } label: {
                    Label("我的曲库", systemImage: "music.note.house")
                        .font(.subheadline.weight(.semibold))
                }
            }

            Section("系统") {
                Label("设置", systemImage: SidebarDestination.settings.symbolName)
                    .tag(SidebarDestination.settings)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                WhaleBrandLockup(compact: true)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 6)
        }
    }

    // MARK: - Window Toolbar (Global Search + Standalone Downloads Button)
    private var toolbarControls: some View {
        WhaleGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appState.isGlobalSearchActive ? WhaleTheme.accentColor : .secondary)

                    TextField("搜索歌曲、歌手、专辑或歌单 (⌘F)", text: $appState.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .focused($isGlobalSearchFocused)
                        .frame(minWidth: 180, idealWidth: 230, maxWidth: 280)
                        .onSubmit {
                            appState.isGlobalSearchActive = true
                            Task { await appState.performSearch() }
                        }

                    if !appState.searchQuery.isEmpty || appState.isGlobalSearchActive {
                        Button(action: {
                            if !appState.searchQuery.isEmpty {
                                appState.searchQuery = ""
                            } else {
                                withAnimation(reduceMotion ? nil : WhaleTheme.springTransition) {
                                    appState.dismissGlobalSearch()
                                    isGlobalSearchFocused = false
                                }
                            }
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(appState.searchQuery.isEmpty ? "退出搜索 (Esc)" : "清空关键词")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .whaleGlassCapsule(interactive: true)

                // Standalone Downloads popover button (excluded from sidebar tabs)
                Button(action: {
                    withAnimation(reduceMotion ? nil : WhaleTheme.springInteractive) {
                        appState.showDownloadsPopover.toggle()
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appState.activeDownloadCount > 0 ? WhaleTheme.accentColor : .primary)
                        Text("下载")
                            .font(.subheadline.weight(.medium))
                        if appState.activeDownloadCount > 0 {
                            Text("\(appState.activeDownloadCount)")
                                .font(.caption2.bold().monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .foregroundStyle(.white)
                                .background(WhaleTheme.accentColor, in: Capsule())
                                .contentTransition(.numericText())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .whaleGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .help("已下载与下载队列 (⌘J)")
                .popover(isPresented: $appState.showDownloadsPopover, arrowEdge: .bottom) {
                    DownloadsView(appState: appState, isCompactPopover: true)
                        .frame(width: 470, height: 520)
                }
            }
        }
    }

    // MARK: - Detail Stage (Content Layer + Global Search Overlay)
    @ViewBuilder
    private var detailStage: some View {
        ZStack {
            detailContent
                .opacity(appState.isGlobalSearchActive ? 0.0 : 1.0)
                .allowsHitTesting(!appState.isGlobalSearchActive)

            if appState.isGlobalSearchActive {
                SearchView(appState: appState, isGlobalOverlay: true)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.985))
                    )
            }
        }
        .animation(reduceMotion ? nil : WhaleTheme.springTransition, value: appState.isGlobalSearchActive)
        .animation(reduceMotion ? nil : WhaleTheme.springTransition, value: appState.selectedDestination)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedDestination {
        case .discover:
            DiscoverView(appState: appState)
        case .favorites:
            LibraryView(appState: appState, section: .favorites)
        case .playlists:
            LibraryView(appState: appState, section: .playlists)
        case .history:
            LibraryView(appState: appState, section: .history)
        case .localMusic:
            LibraryView(appState: appState, section: .local)
        case .settings:
            SettingsView(appState: appState)
        }
    }

    private func collectionDetailModal(_ sheet: FfiMusicSheet) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                TrackArtworkView(urlString: sheet.coverUrl, size: 92, cornerRadius: WhaleRadius.innerControl)
                VStack(alignment: .leading, spacing: 6) {
                    Text(sheet.title)
                        .font(.title2.bold())
                    if let artist = sheet.artist, !artist.isEmpty {
                        Text("\(artist) · \(appState.pluginName(for: sheet.pluginId))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(appState.pluginName(for: sheet.pluginId))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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

            if sheet.tracks.isEmpty {
                ContentUnavailableView("暂无曲目", systemImage: "music.note.list")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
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
        }
        .padding(20)
        .frame(width: 680, height: 520)
    }

    private func errorPill(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button("关闭") {
                appState.errorBanner = nil
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 680)
        .whaleGlassCapsule(interactive: false)
    }

    private func toastPill(_ message: String) -> some View {
        Text(message)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .whaleGlassCapsule(interactive: false)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    /// Handles global keyboard ergonomics:
    /// - `Esc`: dismisses the active global search overlay back to the underlying view.
    /// - `Spacebar`: toggles playback only when focus is outside text editors/fields.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak appState] event in
            // Esc dismisses global search across any page
            if event.keyCode == 53, let appState, appState.isGlobalSearchActive {
                Task { @MainActor in
                    appState.dismissGlobalSearch()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
                return nil
            }

            guard event.keyCode == 49, // Space
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return event
            }
            Task { @MainActor in
                appState?.togglePlayPause()
            }
            return nil
        }
    }
}
