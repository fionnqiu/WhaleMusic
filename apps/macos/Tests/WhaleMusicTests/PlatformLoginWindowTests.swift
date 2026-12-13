import AppKit
import SwiftUI
import WebKit
import WhaleCoreBindings
import XCTest
@testable import WhaleMusic

/// 真实的弹窗、WebKit 独立存储和内核字段校验，仅将网页及网络应答替换成离线样本。
private final class LoginWindowEngine: FfiWhaleEngine {
    @MainActor var attempts: [String] = []

    override func getPlatformLoginConfig(pluginId: String) -> FfiPlatformLoginConfig {
        var config = super.getPlatformLoginConfig(pluginId: pluginId)
        config.desktopUrl = "about:blank"
        config.mobileUrl = "about:blank"
        config.autoClickLogin = false
        return config
    }

    override func verifyAndSavePlatformCookie(
        pluginId: String, cookie: String, force: Bool
    ) async throws -> FfiVerifyPlatformCookieResult {
        await MainActor.run {
            XCTAssertFalse(force)
            attempts.append(cookie)
            let verified = cookie.contains("qm_keyst=complete")
            let account = FfiPlatformAccountInfo(
                platformId: pluginId, loggedIn: verified, userId: verified ? "12345" : nil,
                nickname: verified ? "测试账号" : nil, avatarUrl: nil, isVip: false, vipLabel: nil
            )
            return FfiVerifyPlatformCookieResult(
                verified: verified, canForce: !verified, account: account,
                message: verified ? "验证成功" : "账号校验暂时失败"
            )
        }
    }
}

@MainActor
final class PlatformLoginWindowTests: XCTestCase {
    func testQQWebLoginRecoversWhenThePageFinishesUpdatingItsSession() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try LoginWindowEngine(dataDir: directory.path)
        let state = AppState(engine: engine, dataDir: directory, enableSystemOverlays: false)
        let plugin = try XCTUnwrap(state.plugins.first { $0.id == "tx" })
        var saved = 0
        let sheet = PlatformLoginSheet(plugin: plugin, onSaved: { saved += 1 }, onCancel: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 680),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: sheet.environment(state))
        window.contentView = host
        func webView(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews {
                if let web = webView(in: child) { return web }
            }
            return nil
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while !condition() && ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await waitUntil { webView(in: host) != nil }
        let web = try XCTUnwrap(webView(in: host))
        let store = web.configuration.websiteDataStore.httpCookieStore
        func set(_ name: String, _ value: String, domain: String = ".y.qq.com") async throws {
            let cookie = try XCTUnwrap(HTTPCookie(properties: [
                .name: name, .value: value, .domain: domain, .path: "/"
            ]))
            await store.setCookie(cookie)
        }

        // OAuth 中间页有同名字段，音乐站本身的账号随后才写入。
        try await set("uin", "54321", domain: ".graph.qq.com")
        try await set("qm_keyst", "pending")
        web.reload()
        try await waitUntil { !web.isLoading }
        try await set("uin", "o0012345")
        try await set("uin", "99999", domain: ".qq.com")
        web.reload()
        try await waitUntil { !engine.attempts.isEmpty }
        XCTAssertEqual(engine.attempts, ["qm_keyst=pending; uin=o0012345"])
        XCTAssertEqual(saved, 0)

        // 相同会话可以从暂时的校验失败中恢复，统计字段的变化不会触发额外验证。
        try await set("statistics", "updated")
        try await waitUntil { engine.attempts.count == 2 }
        XCTAssertEqual(engine.attempts, Array(repeating: "qm_keyst=pending; uin=o0012345", count: 2))

        // 同一份会话已经用完补试机会，网页异步补齐信息后仍应自动继续。
        try await set("qm_keyst", "complete")
        try await waitUntil { saved > 0 }
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(engine.attempts.count, 3)
        XCTAssertEqual(engine.attempts.last, "qm_keyst=complete; uin=o0012345")
        XCTAssertEqual(state.platformAccounts.first { $0.platformId == "tx" }?.userId, "12345")
    }
}
