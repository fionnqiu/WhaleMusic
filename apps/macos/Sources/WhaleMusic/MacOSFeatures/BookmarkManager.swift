import AppKit
import Foundation

/// Manages `NSOpenPanel` directory selection and Security-Scoped Bookmarks so user-granted
/// download and local-music folders survive app restarts under macOS sandbox/privacy rules.
@MainActor
final class BookmarkManager {
    static let shared = BookmarkManager()

    private let downloadDirBookmarkKey = "whale.bookmark.downloadDir"
    private let downloadBookmarksKey = "whale.bookmark.downloadDirs"
    private let localScanBookmarksKey = "whale.bookmark.localScanDirs"
    private var activeScopedURLs: [URL] = []
    private let defaults: UserDefaults
    private(set) var needsDownloadAuthorization = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Restores all previously persisted Security-Scoped Bookmarks on launch.
    func restoreBookmarks() {
        _ = restoreDirectories(key: downloadBookmarksKey)
        _ = restoreDirectories(key: localScanBookmarksKey)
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

        do {
            try saveDirectory(url, download: persistAsDownloadDir)
        } catch {
            // 非沙箱交付包仍可直接访问用户选择的目录，明确告知授权持久化失败。
            let alert = NSAlert()
            alert.messageText = "无法保存目录授权"
            alert.informativeText = "重新启动后可能需要再次选择此目录。\n\(error.localizedDescription)"
            alert.runModal()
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

    /// Presents `NSOpenPanel` to choose one or more audio files for local import.
    /// Multi-selection is allowed because users typically import a whole album at once.
    func pickAudioFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的音频文件"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        return panel.runModal() == .OK ? panel.urls : []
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
        restoreDirectories(key: localScanBookmarksKey).map(\.path)
    }

    func saveDirectory(_ url: URL, download: Bool) throws {
        let data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        _ = restoreDirectories(key: download ? downloadBookmarksKey : localScanBookmarksKey, adding: data)
    }

    /// 旧版本只存一个下载目录。按解析后的路径去重，新授权优先，离线卷保留原书签。
    private func restoreDirectories(key: String, adding newBookmark: Data? = nil) -> [URL] {
        var records = defaults.array(forKey: key) as? [Data] ?? []
        if key == downloadBookmarksKey, let old = defaults.data(forKey: downloadDirBookmarkKey) {
            records.append(old)
        }
        if let newBookmark { records.insert(newBookmark, at: 0) }
        var saved: [Data] = []
        var paths = Set<String>()
        var urls: [URL] = []
        var needsAccess = false
        for data in records {
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                relativeTo: nil, bookmarkDataIsStale: &stale
            ) else {
                if !saved.contains(data) { saved.append(data) }
                needsAccess = true
                continue
            }
            guard paths.insert(url.standardizedFileURL.path).inserted else { continue }
            // 每次成功 start 都必须对应一次 stop，重复恢复时不能重复申请。
            if !activeScopedURLs.contains(url), url.startAccessingSecurityScopedResource() {
                activeScopedURLs.append(url)
            }
            if !FileManager.default.isReadableFile(atPath: url.path) { needsAccess = true }
            urls.append(url)
            if stale {
                do {
                    saved.append(try url.bookmarkData(
                        options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil
                    ))
                    continue
                } catch {
                    needsAccess = true
                }
            }
            saved.append(data)
        }
        defaults.set(saved, forKey: key)
        if key == downloadBookmarksKey {
            defaults.removeObject(forKey: downloadDirBookmarkKey)
            needsDownloadAuthorization = needsAccess
        }
        return urls
    }
}
