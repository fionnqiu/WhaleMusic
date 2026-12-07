import AppKit
import SwiftUI
import WhaleCoreBindings

/// Root `NavigationSplitView` shell hosting the 6 unified domains, floating Liquid Glass
/// playback capsule, global error/toast banners, and Spacebar play/pause shortcut handling.
struct ContentView: View {
    @Bindable var appState: AppState
    @State private var keyMonitor: Any?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 260)
        } detail: {
            ZStack(alignment: .bottom) {
                detailContent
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
        }
        .sheet(isPresented: $appState.showNowPlaying) {
            NowPlayingView(appState: appState)
        }
        .onAppear {
            installSpacebarMonitor()
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }
    }

    private var sidebar: some View {
        List(selection: Binding(
            get: { appState.selectedTab },
            set: { newTab in
                if let newTab {
                    appState.selectedTab = newTab
                }
            }
        )) {
            Section("导航") {
                ForEach(AppTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbolName)
                        .tag(tab)
                }
            }

            if !appState.playlists.isEmpty {
                Section("我的歌单") {
                    ForEach(appState.playlists) { playlist in
                        Button(action: {
                            appState.selectedTab = .library
                            appState.selectPlaylist(playlist)
                        }) {
                            Label(playlist.name, systemImage: "music.note.list")
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedTab {
        case .discover:
            DiscoverView(appState: appState)
        case .search:
            SearchView(appState: appState)
        case .library:
            LibraryView(appState: appState)
        case .downloads:
            DownloadsView(appState: appState)
        case .plugins:
            PluginsView(appState: appState)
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

    /// Intercepts Spacebar only when focus is outside text editors/fields so typing spaces remains unaffected.
    private func installSpacebarMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak appState] event in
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
