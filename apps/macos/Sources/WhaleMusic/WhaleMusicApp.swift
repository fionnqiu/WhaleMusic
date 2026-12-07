import AppKit
import SwiftUI

/// AppKit delegate configuring regular activation policy, runtime Dock brand icon, and
/// clean release of security-scoped bookmarks on termination.
@MainActor
final class WhaleAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = WhaleDockIconFactory.makeIconImage()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        BookmarkManager.shared.stopAllBookmarks()
    }
}

/// Entry point for the native macOS SwiftUI (Liquid Glass) WhaleMusic application.
@main
struct WhaleMusicApp: App {
    @NSApplicationDelegateAdaptor(WhaleAppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("WhaleMusic") {
            ContentView(appState: appState)
                .tint(WhaleTheme.accentColor)
                .frame(minWidth: 960, minHeight: 660)
        }
        .windowStyle(.automatic)
        .commands {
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
                Button(appState.isPlaying ? "暂停" : "播放") {
                    appState.togglePlayPause()
                }
                Button("上一首") {
                    appState.playPrevious()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                Button("下一首") {
                    appState.playNext()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                Divider()
                Button("查看下载队列与已下载") {
                    appState.showDownloadsPopover.toggle()
                }
                .keyboardShortcut("j", modifiers: .command)
                Button(appState.showNowPlaying ? "收起沉浸播放页" : "打开沉浸播放页") {
                    appState.showNowPlaying.toggle()
                }
                .keyboardShortcut("l", modifiers: .command)
            }
        }
    }
}
