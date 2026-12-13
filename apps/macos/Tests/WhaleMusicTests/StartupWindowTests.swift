import AppKit
import SwiftUI
import XCTest
@testable import WhaleMusic

@MainActor
final class StartupWindowTests: XCTestCase {
    /// 同一个窗口必须从等待转为错误提示，再从重试转为真实曲库。重建窗口会掩盖丢失的订阅。
    func testFirstWindowReactsToFailureAndSuccessfulRetry() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // 仍从正式的「发现」入口启动，关闭临时库的联网平台，保证测试完全离线。
        let key = String(repeating: "ab", count: 32)
        let existingKey = CredentialKeyStore.Keychain(read: { key }, add: { _ in
            XCTFail("已有密钥不应被替换")
            return -1
        })
        do {
            let engine = try CredentialKeyStore.openEngine(in: directory, keychain: existingKey)
            for id in ["tx", "wy", "kg"] {
                try engine.setPluginEnabled(pluginId: id, enabled: false)
            }
        }
        let startup = WhaleAppDelegate()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: WhaleStartupView(appDelegate: startup))
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // 观察宿主中真实的等待控件和主界面分栏，不访问用户的系统辅助功能或钥匙串。
        func contains(_ type: NSView.Type, in view: NSView) -> Bool {
            view.isKind(of: type) || view.subviews.contains { contains(type, in: $0) }
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !condition() && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
        }
        func readingKeychain() -> Bool {
            if case .readingKeychain = startup.phase { return true }
            return false
        }
        try await waitUntil { contains(NSProgressIndicator.self, in: host) }
        XCTAssertTrue(contains(NSProgressIndicator.self, in: host))
        // 在后台模拟系统正在等待授权，随后用户拒绝。先验证等待提示，再检查失败能否重试。
        let denied = DispatchSemaphore(value: 0)
        let locked = CredentialKeyStore.Keychain(read: {
            _ = denied.wait(timeout: .now() + 4)
            throw CredentialKeyStore.Failure.keyUnavailable
        }, add: existingKey.add)
        startup.openLibrary(in: directory, keychain: locked, enableSystemOverlays: false)
        XCTAssertTrue(readingKeychain())
        XCTAssertNil(startup.appState)
        denied.signal()
        try await waitUntil { !contains(NSProgressIndicator.self, in: host) }
        XCTAssertFalse(contains(NSProgressIndicator.self, in: host), "失败时原窗口应退出等待状态")
        guard case .failed = startup.phase else { return XCTFail("拒绝授权后应出现重试提示") }
        // 在重试中人为挂起一次加载，覆盖进度恢复及多窗口同时请求打开同一曲库。
        let granted = DispatchSemaphore(value: 0)
        let unlocked = CredentialKeyStore.Keychain(read: {
            _ = granted.wait(timeout: .now() + 4)
            return key
        }, add: existingKey.add)
        let duplicate = CredentialKeyStore.Keychain(read: {
            XCTFail("加载中或已就绪时不应重复打开曲库")
            return nil
        }, add: { _ in -1 })
        startup.openLibrary(in: directory, keychain: unlocked, enableSystemOverlays: false)
        startup.openLibrary(in: directory, keychain: duplicate, enableSystemOverlays: false)
        try await waitUntil { readingKeychain() && contains(NSProgressIndicator.self, in: host) }
        XCTAssertTrue(readingKeychain())
        XCTAssertTrue(contains(NSProgressIndicator.self, in: host))
        granted.signal()
        try await waitUntil { contains(NSSplitView.self, in: host) }
        XCTAssertNotNil(startup.appState)
        XCTAssertTrue(contains(NSSplitView.self, in: host), "曲库就绪后原窗口应显示主界面")
        XCTAssertFalse(contains(NSProgressIndicator.self, in: host))
        startup.openLibrary(in: directory, keychain: duplicate, enableSystemOverlays: false)
        await Task.yield()
        XCTAssertNotNil(startup.appState)
    }
}
