import AppKit
import Foundation

/// Displays live synchronized lyric lines in the macOS top menu bar (`NSStatusItem`)
/// along with quick playback and desktop-lyrics toggles in its dropdown menu.
@MainActor
final class MenuBarLyricsController: NSObject {
    private var statusItem: NSStatusItem?
    private weak var appState: AppState?

    private var playPauseItem: NSMenuItem?
    private var desktopLyricsItem: NSMenuItem?
    private var trackInfoItem: NSMenuItem?

    func attach(to appState: AppState) {
        self.appState = appState
        syncVisibility()
    }

    func syncVisibility() {
        guard let appState else { return }
        if appState.menuBarLyricsEnabled {
            ensureStatusItem()
            updateDisplay()
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    func updateDisplay() {
        guard let appState, appState.menuBarLyricsEnabled else { return }
        ensureStatusItem()
        guard let button = statusItem?.button else { return }

        let rawLine: String
        if !appState.activeLyricText.isEmpty {
            rawLine = appState.activeLyricText
        } else if let track = appState.currentTrack {
            rawLine = "\(track.title) - \(track.artist)"
        } else {
            rawLine = "WhaleMusic"
        }

        // Keep menu bar width bounded so other system status icons aren't crowded out.
        let truncated = rawLine.count > 28 ? String(rawLine.prefix(27)) + "…" : rawLine
        button.title = " ♪ \(truncated)"

        if let track = appState.currentTrack {
            trackInfoItem?.title = "\(track.title) — \(track.artist)"
        } else {
            trackInfoItem?.title = "未在播放"
        }
        playPauseItem?.title = appState.wantsPlayback ? "暂停" : "播放"
        desktopLyricsItem?.state = appState.desktopLyricsEnabled ? .on : .off
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        item.button?.title = " ♪ WhaleMusic"

        let menu = NSMenu()
        let info = NSMenuItem(title: "未在播放", action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        let playPause = NSMenuItem(title: "播放 / 暂停", action: #selector(handleTogglePlayPause), keyEquivalent: "")
        playPause.target = self
        menu.addItem(playPause)

        let prev = NSMenuItem(title: "上一首", action: #selector(handlePrevious), keyEquivalent: "")
        prev.target = self
        menu.addItem(prev)

        let next = NSMenuItem(title: "下一首", action: #selector(handleNext), keyEquivalent: "")
        next.target = self
        menu.addItem(next)

        menu.addItem(.separator())

        let desktopToggle = NSMenuItem(title: "悬浮桌面歌词", action: #selector(handleToggleDesktopLyrics), keyEquivalent: "")
        desktopToggle.target = self
        menu.addItem(desktopToggle)

        let showWindow = NSMenuItem(title: "显示 WhaleMusic 主窗口", action: #selector(handleShowMainWindow), keyEquivalent: "")
        showWindow.target = self
        menu.addItem(showWindow)

        item.menu = menu
        self.trackInfoItem = info
        self.playPauseItem = playPause
        self.desktopLyricsItem = desktopToggle
        self.statusItem = item
    }

    @objc private func handleTogglePlayPause() {
        appState?.togglePlayPause()
    }

    @objc private func handlePrevious() {
        appState?.playPrevious()
    }

    @objc private func handleNext() {
        appState?.playNext()
    }

    @objc private func handleToggleDesktopLyrics() {
        guard let appState else { return }
        appState.desktopLyricsEnabled.toggle()
        appState.refreshLyricsOverlays()
    }

    @objc private func handleShowMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { !($0 is NSPanel) })?.makeKeyAndOrderFront(nil)
    }
}
