import AppKit
import SwiftUI

/// AppKit delegate configuring regular activation policy, runtime Dock brand icon, and
/// clean release of security-scoped bookmarks on termination.
@MainActor
final class WhaleAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    enum StartupPhase {
        case idle, readingKeychain, opening, ready(AppState), failed
    }

    @Published private(set) var phase: StartupPhase = .idle
    var appState: AppState? {
        guard case .ready(let state) = phase else { return nil }
        return state
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = WhaleDockIconFactory.makeIconImage()
        NSApp.activate(ignoringOtherApps: true)
        openLibrary()
    }

    func openLibrary() {
        openLibrary(in: AppState.defaultDataDirectory(), keychain: .system, enableSystemOverlays: true)
    }

    // 整个进程共享一次启动，避免多窗口和连续重试同时打开原库。
    func openLibrary(in directory: URL, keychain: CredentialKeyStore.Keychain, enableSystemOverlays: Bool) {
        switch phase {
        case .idle, .failed: phase = .readingKeychain
        case .readingKeychain, .opening, .ready: return
        }
        // 系统授权窗口可能长时间等待输入，后台线程只上报进度，所有界面更新都在主线程。
        let willOpenDatabase: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, case .readingKeychain = self.phase else { return }
                self.phase = .opening
            }
        }
        Task {
            do {
                let engine = try await Task.detached(priority: .userInitiated) {
                    try CredentialKeyStore.openEngine(
                        in: directory, keychain: keychain, willOpenDatabase: willOpenDatabase
                    )
                }.value
                phase = .ready(AppState(engine: engine, dataDir: directory, enableSystemOverlays: enableSystemOverlays))
            } catch {
                phase = .failed
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 退出后异步写入可能来不及执行，先同步保存最后的播放位置。
        appState?.saveLastPlaybackState(force: true, synchronous: true)
        BookmarkManager.shared.stopAllBookmarks()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Entry point for the native macOS SwiftUI (Liquid Glass) WhaleMusic application.
@main
struct WhaleMusicApp: App {
    @NSApplicationDelegateAdaptor(WhaleAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("WhaleMusic") {
            WhaleStartupView(appDelegate: appDelegate)
        }
        .windowStyle(.automatic)
        .commands {
            WhaleMusicCommands(appDelegate: appDelegate)
        }
    }
}

// 首个窗口早于异步加载完成。直接在窗口内容订阅，成功和失败都能更新已创建的窗口。
struct WhaleStartupView: View {
    @ObservedObject var appDelegate: WhaleAppDelegate

    var body: some View {
        Group {
            switch appDelegate.phase {
            case .ready(let appState):
                ContentView(appState: appState)
            case .readingKeychain:
                VStack(spacing: 12) {
                    ProgressView("正在读取登录钥匙串…")
                    Text("如果系统提示授权，请在系统弹窗中选择「允许」，随后将自动打开曲库。")
                        .foregroundStyle(.secondary)
                }
            case .failed:
                ContentUnavailableView {
                    Label("无法安全打开曲库", systemImage: "lock.trianglebadge.exclamationmark")
                } description: {
                    Text("请解锁登录钥匙串，并确认原曲库目录和凭据密钥可用后重试。")
                } actions: {
                    Button("重试") { appDelegate.openLibrary() }
                        .keyboardShortcut(.defaultAction)
                }
            case .idle, .opening:
                ProgressView("正在打开曲库…")
            }
        }
        .tint(WhaleTheme.accentColor)
        .frame(minWidth: 960, minHeight: 660)
    }
}

// 菜单有独立的生命周期，和窗口分别监听同一个启动状态。
private struct WhaleMusicCommands: Commands {
    @ObservedObject var appDelegate: WhaleAppDelegate

    var body: some Commands {
        if let appState = appDelegate.appState {
            CommandGroup(replacing: .appSettings) {
                Button("设置与音源…") {
                    appState.openSettings(tab: .plugins)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(after: .textEditing) {
                Button("全局搜索音乐") {
                    appState.activateGlobalSearch()
                }
                .keyboardShortcut("f", modifiers: .command)
            }

            CommandMenu("播放控制") {
                Button(appState.wantsPlayback ? "暂停" : "播放") {
                    appState.togglePlayPause()
                }
                .keyboardShortcut(.space, modifiers: [])
                Button("上一首") {
                    appState.playPrevious()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                Button("下一首") {
                    appState.playNext()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                Divider()
                Button("切换循环模式") {
                    appState.cycleLoopMode()
                }
                Button("喜欢当前歌曲") {
                    if let track = appState.currentTrack {
                        appState.toggleFavorite(track)
                    }
                }
                .disabled(appState.currentTrack == nil)
                Divider()
                Button("查看下载队列与已下载") {
                    appState.showDownloadsPopover.toggle()
                }
                .keyboardShortcut("j", modifiers: .command)
                Button(appState.showNowPlaying ? "收起沉浸播放页" : "打开沉浸播放页") {
                    appState.showNowPlaying.toggle()
                }
                .keyboardShortcut("l", modifiers: .command)
                Button(appState.menuBarLyricsEnabled ? "关闭菜单栏歌词" : "显示菜单栏歌词") {
                    appState.menuBarLyricsEnabled.toggle()
                }
                Button(appState.desktopLyricsEnabled ? "关闭桌面歌词" : "显示桌面歌词") {
                    appState.desktopLyricsEnabled.toggle()
                }
            }
        }
    }
}
