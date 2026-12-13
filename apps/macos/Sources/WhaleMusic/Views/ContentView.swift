import AppKit
import SwiftUI
import WhaleCoreBindings

/// Root macOS `NavigationSplitView` shell:
/// - Sidebar exposes 3 top-level destinations (`发现`, `我的曲库` with collapsible level-2 items, `设置`).
/// - Window toolbar integrates the global Liquid Glass search (`⌘F`) and a standalone Downloads popover entry.
/// - Settings embeds the full audio-source hub so no extra sidebar tabs clutter navigation.
struct ContentView: View {
    @Bindable var appState: AppState
    @State private var keyMonitor: Any?
    @State private var isLibraryExpanded = true
    @FocusState private var isGlobalSearchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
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
                .navigationTitle(appState.showNowPlaying ? "" : currentWindowTitle)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        toolbarControls
                    }
                }
            }
            // 进入全屏沉浸播放页时彻底隐去底层分栏与侧栏标题栏视觉材质，消除左上角灰块和标题栏透出
            .opacity(appState.showNowPlaying ? 0.0 : 1.0)
            .allowsHitTesting(!appState.showNowPlaying)
            .accessibilityHidden(appState.showNowPlaying)

            // Apple Music 风格全窗口沉浸播放浮层：直接覆盖主窗口，避免孤立弹窗割裂感
            if appState.showNowPlaying {
                NowPlayingView(appState: appState)
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .bottom).combined(with: .opacity)
                            )
                    )
                    .zIndex(10)
            }
        }
        .background(WindowChromeConfigurator(isImmersive: appState.showNowPlaying))
        .toolbar(appState.showNowPlaying ? .hidden : .visible, for: .windowToolbar)
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition), value: appState.showNowPlaying)
        .onChange(of: appState.searchFieldFocusTrigger) { _, _ in
            isGlobalSearchFocused = true
        }
        .onChange(of: appState.isGlobalSearchActive) { _, active in
            if !active { isGlobalSearchFocused = false }
        }
        .onChange(of: isGlobalSearchFocused) { _, focused in
            if focused {
                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                    appState.isGlobalSearchActive = true
                }
            }
        }
        .onChange(of: appState.searchQuery) { _, newValue in
            if !newValue.isEmpty && !appState.isGlobalSearchActive {
                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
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
        if let route = appState.collectionRoute {
            return route.title
        }
        return appState.selectedDestination.title
    }

    // MARK: - Sidebar (3 Top-Level Items + Collapsible Library Level-2)
    private var sidebar: some View {
        List(selection: Binding(
            get: { appState.selectedDestination },
            set: { nextDest in
                guard let nextDest else { return }
                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                    appState.dismissGlobalSearch()
                    appState.closeCollection(restoringOrigin: false)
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
                        .badge(appState.customPlaylists.count + appState.cloudSheets.count)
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
                                appState.clearSearchResults()
                            } else {
                                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                                    appState.dismissGlobalSearch()
                                    isGlobalSearchFocused = false
                                }
                            }
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.whaleContent)
                        .help(appState.searchQuery.isEmpty ? "退出搜索 (Esc)" : "清空关键词")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .whaleGlassCapsule(interactive: true)

                // Standalone Downloads popover button (excluded from sidebar tabs)
                Button(action: {
                    withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive)) {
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
                .buttonStyle(.whaleContent)
                .help("已下载与下载队列 (⌘J)")
                .popover(isPresented: $appState.showDownloadsPopover, arrowEdge: .bottom) {
                    DownloadsView(appState: appState, isCompactPopover: true)
                        .frame(width: 500, height: 540)
                }
            }
        }
    }

    // MARK: - Detail Stage (Content Layer + Detail Container + Global Search Overlay)
    @ViewBuilder
    private var detailStage: some View {
        ZStack {
            detailContent
                .opacity(appState.isGlobalSearchActive ? 0.0 : 1.0)
                .allowsHitTesting(!appState.isGlobalSearchActive)

            if let route = appState.collectionRoute, !appState.isGlobalSearchActive {
                CollectionDetailView(route: route, appState: appState)
                    .id(route.id)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .move(edge: .trailing))
                    )
                    .zIndex(1)
            }

            // 详情覆盖期间保留搜索列表实例和滚动位置，同时禁止隐藏列表接收点击。
            if appState.isGlobalSearchActive || appState.hasSearchBehindDetail {
                SearchView(appState: appState, isGlobalOverlay: true)
                    .opacity(appState.isGlobalSearchActive ? 1 : 0)
                    .allowsHitTesting(appState.isGlobalSearchActive)
                    .accessibilityHidden(!appState.isGlobalSearchActive)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.985))
                    )
                    .zIndex(2)
            }
        }
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition), value: appState.isGlobalSearchActive)
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition), value: appState.selectedDestination)
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition), value: appState.collectionRoute?.id)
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
            .buttonStyle(.whaleTool)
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
    /// - `Esc`: dismisses the immersive Now Playing overlay first (unless an inner modal sheet is open),
    ///   then leaves the detail container, then dismisses the global search overlay.
    /// - `Spacebar`: toggles playback only when focus is outside text editors/fields.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak appState] event in
            if event.keyCode == 53, let appState {
                // 若当前有嵌套二级弹窗（如定时关闭/换源），交由系统先关闭弹窗而非收起整个播放页
                if NSApp.keyWindow?.attachedSheet != nil {
                    return event
                }
                if appState.showNowPlaying {
                    Task { @MainActor in appState.showNowPlaying = false }
                    return nil
                }
                if appState.collectionRoute != nil, !appState.isGlobalSearchActive {
                    Task { @MainActor in appState.closeCollection() }
                    return nil
                }
                if appState.isGlobalSearchActive {
                    Task { @MainActor in
                        appState.dismissGlobalSearch()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    return nil
                }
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

/// 协调宿主 NSWindow 顶部标题栏外观：在全窗口沉浸播放页下将标题栏置为全透明无分割线且隐藏窗口标题，
/// 让红黄绿交通灯自然浮于全幅专辑光晕之上，退出播放页后立即恢复标准桌面工具栏风格。
private struct WindowChromeConfigurator: NSViewRepresentable {
    let isImmersive: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                apply(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                apply(to: window)
            }
        }
    }

    private func apply(to window: NSWindow) {
        if isImmersive {
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        } else {
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.titlebarSeparatorStyle = .automatic
        }
    }
}
