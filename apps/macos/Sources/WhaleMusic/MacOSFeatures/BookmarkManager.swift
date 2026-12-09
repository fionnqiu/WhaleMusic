import AppKit
import Foundation

/// Manages `NSOpenPanel` directory selection and Security-Scoped Bookmarks so user-granted
/// download and local-music folders survive app restarts under macOS sandbox/privacy rules.
@MainActor
final class BookmarkManager {
    static let shared = BookmarkManager()

    private let downloadDirBookmarkKey = "whale.bookmark.downloadDir"
    private let localScanBookmarksKey = "whale.bookmark.localScanDirs"
    private var activeScopedURLs: [URL] = []

    private init() {}

    /// Restores all previously persisted Security-Scoped Bookmarks on launch.
    func restoreBookmarks() {
        if let data = UserDefaults.standard.data(forKey: downloadDirBookmarkKey) {
            _ = startAccessingBookmark(data)
        }
        if let list = UserDefaults.standard.array(forKey: localScanBookmarksKey) as? [Data] {
            for data in list {
                _ = startAccessingBookmark(data)
            }
        }
    }

    /// Releases active security-scoped resource claims on app termination.
    func stopAllBookmarks() {
        for url in activeScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedURLs.removeAll()
    }

    /// Presents `NSOpenPanel` to choose a directory and persists its security-scoped bookmark.
    func pickDirectory(title: String, prompt: String, persistAsDownloadDir: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }

        if persistAsDownloadDir {
            saveDownloadDirBookmark(url)
        } else {
            appendLocalScanBookmark(url)
        }
        return url
    }

    /// Presents `NSOpenPanel` to choose a `.js` plugin script file.
    func pickPluginJavaScriptFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择落雪 (LX Music) 自定义音源脚本 (.js)"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.javaScript, .sourceCode]
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Presents `NSOpenPanel` to choose a `.whalebkp` backup file for import.
    func pickBackupFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择 .whalebkp 备份包"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Presents `NSSavePanel` to pick destination path for `.whalebkp` backup export.
    func pickBackupSavePath(defaultName: String = "WhaleMusic-Backup.whalebkp") -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出 WhaleMusic 备份包"
        panel.prompt = "导出"
        panel.nameFieldStringValue = defaultName
        return panel.runModal() == .OK ? panel.url : nil
    }

    func savedLocalScanPaths() -> [String] {
        guard let list = UserDefaults.standard.array(forKey: localScanBookmarksKey) as? [Data] else {
            return []
        }
        return list.compactMap { data in
            var isStale = false
            return (try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ))?.path
        }
    }

    private func saveDownloadDirBookmark(_ url: URL) {
        guard let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }
        UserDefaults.standard.set(data, forKey: downloadDirBookmarkKey)
        _ = startAccessingBookmark(data)
    }

    private func appendLocalScanBookmark(_ url: URL) {
        guard let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }
        var existing = (UserDefaults.standard.array(forKey: localScanBookmarksKey) as? [Data]) ?? []
        if !existing.contains(data) {
            existing.append(data)
            UserDefaults.standard.set(existing, forKey: localScanBookmarksKey)
        }
        _ = startAccessingBookmark(data)
    }

    private func startAccessingBookmark(_ data: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        if url.startAccessingSecurityScopedResource() {
            if !activeScopedURLs.contains(url) {
                activeScopedURLs.append(url)
            }
        }
        return url
    }
}
