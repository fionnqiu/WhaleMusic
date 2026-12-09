import AppKit
import SwiftUI
import WebKit
import WhaleCoreBindings

/// Platform-specific login URL, Cookie domain filter, and auth-cookie predicate
/// shared across all 4 built-in Rust platforms (`wy`, `tx`, `kg`, `kw`).
struct PlatformLoginConfig {
    let platformId: String
    let title: String
    let loginURL: URL
    let domainSuffixes: [String]
    let tip: String
    let isAuthenticated: ([String: String]) -> Bool

    static func config(for pluginId: String) -> PlatformLoginConfig? {
        switch pluginId.lowercased() {
        case "wy":
            return PlatformLoginConfig(
                platformId: "wy",
                title: "网易云音乐",
                loginURL: URL(string: "https://music.163.com/#/login")!,
                domainSuffixes: ["163.com"],
                tip: "可使用网易云 App 扫码或手机号登录，检测到 MUSIC_U 后将自动回填 Cookie",
                isAuthenticated: { cookies in
                    !(cookies["MUSIC_U"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            )
        case "tx":
            return PlatformLoginConfig(
                platformId: "tx",
                title: "QQ 音乐",
                loginURL: URL(string: "https://y.qq.com/")!,
                domainSuffixes: ["qq.com"],
                tip: "请点击右上角「登录」，使用 QQ / 微信扫码登录后将自动回填 Cookie",
                isAuthenticated: { cookies in
                    let k1 = (cookies["qm_keyst"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let k2 = (cookies["qqmusic_key"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return !k1.isEmpty || !k2.isEmpty
                }
            )
        case "kg":
            return PlatformLoginConfig(
                platformId: "kg",
                title: "酷狗音乐",
                loginURL: URL(string: "https://www.kugou.com/")!,
                domainSuffixes: ["kugou.com"],
                tip: "请点击页面顶部「登录」完成扫码或账号验证，成功后将自动提取 Cookie",
                isAuthenticated: { cookies in
                    let t = (cookies["t"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let token = (cookies["token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let uid = (cookies["userid"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let kugooId = (cookies["KugooID"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let hasUid = (!uid.isEmpty && uid != "0") || (!kugooId.isEmpty && kugooId != "0")
                    return (t.count >= 16 && hasUid) || (!token.isEmpty && hasUid)
                }
            )
        case "kw":
            return PlatformLoginConfig(
                platformId: "kw",
                title: "酷我音乐",
                loginURL: URL(string: "https://www.kuwo.cn/")!,
                domainSuffixes: ["kuwo.cn"],
                tip: "请点击页面顶部「登录」完成扫码或账号登录，成功后将自动提取 Cookie",
                isAuthenticated: { cookies in
                    let uid = (cookies["userid"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let websid = (cookies["websid"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let kwToken = (cookies["kw_token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return !uid.isEmpty && uid != "0" && (!websid.isEmpty || !kwToken.isEmpty)
                }
            )
        default:
            return nil
        }
    }
}

/// Modal popup embedding an isolated `WKWebView` pointing at the official
/// platform login page and capturing HttpOnly cookies automatically via
/// `WKHTTPCookieStore`.
struct PlatformLoginSheet: View {
    let plugin: FfiPluginMeta
    let onCaptured: (String) -> Void
    let onCancel: () -> Void

    @State private var reloadTick = 0
    @State private var manualExtractTick = 0
    @State private var isLoading = true
    @State private var statusMessage = "请在下方官方页面完成登录，成功后将自动提取并保存 Cookie"

    private var config: PlatformLoginConfig {
        PlatformLoginConfig.config(for: plugin.id) ?? PlatformLoginConfig(
            platformId: plugin.id,
            title: plugin.name,
            loginURL: URL(string: plugin.srcUrl ?? "https://music.163.com")!,
            domainSuffixes: [],
            tip: "请在官方页面完成登录后点击「提取 Cookie」",
            isAuthenticated: { !$0.isEmpty }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("登录 \(config.title)")
                        .font(.headline)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer()

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                Button("刷新") {
                    reloadTick += 1
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("提取 Cookie") {
                    manualExtractTick += 1
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("关闭") {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            PlatformLoginWebView(
                config: config,
                reloadTick: reloadTick,
                manualExtractTick: manualExtractTick,
                isLoading: $isLoading,
                statusMessage: $statusMessage,
                onCookieCaptured: { cookie in
                    onCaptured(cookie)
                }
            )
        }
        .frame(width: 920, height: 660)
        .onAppear {
            statusMessage = config.tip
        }
    }
}

private struct PlatformLoginWebView: NSViewRepresentable {
    let config: PlatformLoginConfig
    let reloadTick: Int
    let manualExtractTick: Int
    @Binding var isLoading: Bool
    @Binding var statusMessage: String
    let onCookieCaptured: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let webConfig = WKWebViewConfiguration()
        // Use a non-persistent store per popup so prior accounts never leak into fresh logins.
        webConfig.websiteDataStore = .nonPersistent()
        webConfig.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: webConfig)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.attach(webView: webView)
        webView.load(URLRequest(url: config.loginURL))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastReloadTick != reloadTick {
            context.coordinator.lastReloadTick = reloadTick
            webView.reload()
        }
        if context.coordinator.lastManualTick != manualExtractTick {
            context.coordinator.lastManualTick = manualExtractTick
            context.coordinator.inspectCookies(manual: true)
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: PlatformLoginWebView
        var lastReloadTick = 0
        var lastManualTick = 0
        private weak var webView: WKWebView?
        private var pollTimer: Timer?
        private var hasCaptured = false

        init(parent: PlatformLoginWebView) {
            self.parent = parent
        }

        deinit {
            pollTimer?.invalidate()
        }

        func attach(webView: WKWebView) {
            self.webView = webView
            pollTimer?.invalidate()
            // Poll cookies every 1.5s to catch QR/AJAX logins that update cookies without full page navigation.
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.inspectCookies(manual: false)
                }
            }
        }

        func stopPolling() {
            pollTimer?.invalidate()
            pollTimer = nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            inspectCookies(manual: false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        /// Redirect `target="_blank"` or `window.open` login popups into the same
        /// WKWebView so OAuth flows complete inside one modal sheet.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func inspectCookies(manual: Bool) {
            guard !hasCaptured, let webView else { return }
            let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
            cookieStore.getAllCookies { [weak self] cookies in
                Task { @MainActor [weak self] in
                    guard let self, !self.hasCaptured else { return }
                    let suffixes = self.parent.config.domainSuffixes
                    var merged: [String: String] = [:]
                    for cookie in cookies {
                        let dom = cookie.domain.lowercased()
                        let matches = suffixes.isEmpty || suffixes.contains { suffix in
                            dom == suffix || dom.hasSuffix(".\(suffix)")
                        }
                        if matches && !cookie.name.isEmpty && !cookie.value.isEmpty {
                            merged[cookie.name] = cookie.value
                        }
                    }

                    let header = merged.keys.sorted()
                        .map { "\($0)=\(merged[$0] ?? "")" }
                        .joined(separator: "; ")

                    if self.parent.config.isAuthenticated(merged) {
                        self.hasCaptured = true
                        self.stopPolling()
                        self.parent.onCookieCaptured(header)
                    } else if manual {
                        if !header.isEmpty {
                            self.hasCaptured = true
                            self.stopPolling()
                            self.parent.onCookieCaptured(header)
                        } else {
                            self.parent.statusMessage = "暂未检测到有效登录 Cookie，请确认已在页面中完成登录后再试"
                        }
                    }
                }
            }
        }
    }
}
