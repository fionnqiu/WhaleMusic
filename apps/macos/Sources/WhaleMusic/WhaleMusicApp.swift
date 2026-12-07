import AppKit
import SwiftUI

/// AppKit delegate configuring regular activation policy and releasing security-scoped
/// bookmarks cleanly on termination, including when launched via `swift run`.
@MainActor
final class WhaleAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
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
                .frame(minWidth: 960, minHeight: 660)
        }
        .windowStyle(.automatic)
        .commands {
            CommandGroup(after: .textEditing) {
                Button("搜索音乐") {
                    appState.selectedTab = .search
                    appState.searchFieldFocusTrigger = UUID()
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
                Button(appState.showNowPlaying ? "收起沉浸播放页" : "打开沉浸播放页") {
                    appState.showNowPlaying.toggle()
                }
                .keyboardShortcut("l", modifiers: .command)
            }
        }
    }
}
