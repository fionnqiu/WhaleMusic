import AppKit
import SwiftUI

/// Borderless, floating `NSPanel` displaying synchronized desktop lyrics across all macOS Spaces
/// with customizable typography, drag-to-reposition, and click-through mouse-event locking.
@MainActor
final class DesktopLyricsPanelController {
    private var panel: NSPanel?
    private weak var appState: AppState?

    func attach(to appState: AppState) {
        self.appState = appState
        syncState()
    }

    func syncState() {
        guard let appState else { return }
        if appState.desktopLyricsEnabled {
            ensurePanel(appState: appState)
            panel?.ignoresMouseEvents = appState.desktopLyricsLocked
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func ensurePanel(appState: AppState) {
        if let panel {
            panel.ignoresMouseEvents = appState.desktopLyricsLocked
            return
        }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let width: CGFloat = 680
        // 为 44 磅原文、双语译文、上下内边距及悬停工具栏同时预留空间。
        let height: CGFloat = 164
        let initialRect = NSRect(
            x: screenFrame.midX - width / 2,
            y: screenFrame.minY + 72,
            width: width,
            height: height
        )

        // Use `.nonactivatingPanel` so dragging or hovering lyrics never steals focus from user apps.
        let panel = NSPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = appState.desktopLyricsLocked

        let hostingView = NSHostingView(rootView: DesktopLyricsOverlayView(appState: appState))
        hostingView.frame = NSRect(origin: .zero, size: initialRect.size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        self.panel = panel
    }
}

private struct DesktopLyricsOverlayView: View {
    let appState: AppState
    @State private var isHovering = false

    var body: some View {
        let tintColor = Color(hex: appState.desktopLyricsColorHex) ?? .white
        let primaryText = appState.activeLyricText.isEmpty
            ? (appState.currentTrack.map { "\($0.title) — \($0.artist)" } ?? "WhaleMusic 桌面歌词")
            : appState.activeLyricText

        VStack(spacing: 6) {
            if isHovering && !appState.desktopLyricsLocked {
                HStack(spacing: 10) {
                    Button(action: { appState.togglePlayPause() }) {
                        Image(systemName: appState.isPlaying ? "pause.fill" : "play.fill")
                    }
                    Button(action: { appState.playNext() }) {
                        Image(systemName: "forward.fill")
                    }
                    Button(action: { appState.setShowTranslation(!appState.showTranslation) }) {
                        Text(appState.showTranslation ? "译" : "原")
                            .font(.caption2.bold())
                    }
                    Button(action: {
                        appState.desktopLyricsLocked = true
                        appState.refreshLyricsOverlays()
                    }) {
                        Label("锁定穿透", systemImage: "lock.fill")
                            .font(.caption2)
                    }
                    Button(action: {
                        appState.desktopLyricsEnabled = false
                        appState.refreshLyricsOverlays()
                    }) {
                        Image(systemName: "xmark")
                    }
                }
                .buttonStyle(.whaleContent)
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .transition(.opacity)
            }

            VStack(spacing: 3) {
                Text(primaryText)
                    .font(.system(size: appState.desktopLyricsFontSize, weight: .bold, design: .rounded))
                    .foregroundStyle(tintColor)
                    .shadow(color: .black.opacity(0.75), radius: 5, x: 0, y: 2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if appState.showTranslation, let tr = appState.activeLyricTranslation, !tr.isEmpty {
                    Text(tr)
                        .font(.system(size: max(12, appState.desktopLyricsFontSize * 0.62), weight: .medium, design: .rounded))
                        .foregroundStyle(tintColor.opacity(0.86))
                        .shadow(color: .black.opacity(0.7), radius: 4, x: 0, y: 1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.black.opacity(isHovering && !appState.desktopLyricsLocked ? 0.35 : 0.16))
            )
            .opacity(appState.desktopLyricsOpacity)
        }
        // 工具栏向上展开，悬停时歌词基线保持稳定。
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.18)) {
                isHovering = hovering
            }
        }
    }
}

extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let int = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
