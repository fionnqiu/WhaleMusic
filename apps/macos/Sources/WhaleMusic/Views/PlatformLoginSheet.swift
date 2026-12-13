import AppKit
import SwiftUI
import WebKit
import WhaleCoreBindings

/// Modal popup offering two login modes backed by the shared Rust core (`FfiPlatformLoginConfig`):
/// - Web login: an isolated `WKWebView` that captures HttpOnly cookies via `WKHTTPCookieStore`
///   and validates credential keys through core (`isPlatformCookieAuthenticated`).
/// - Cookie login: core validates the snapshot before saving (`verifyAndSavePlatformCookie`).
struct PlatformLoginSheet: View {
    let plugin: FfiPluginMeta
    let onSaved: () -> Void
    let onCancel: () -> Void
    var startWithCookie = false

    @Environment(AppState.self) private var appState
    @State private var loginConfig: FfiPlatformLoginConfig?
    @State private var loginMode: LoginMode = .web
    @State private var cookieDraft = ""
    @State private var isVerifying = false
    @State private var failedSnapshot: String?
    @State private var reloadTick = 0
    @State private var manualExtractTick = 0
    @State private var isLoading = true
    @State private var statusMessage = ""
    @State private var useDesktopSite = true

    enum LoginMode: String, CaseIterable, Identifiable {
        case web = "网页登录"
        case cookie = "Cookie 登录"
        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .web: return "qrcode.viewfinder"
            case .cookie: return "key"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            if startWithCookie && loginConfig == nil {
                ProgressView()
            } else if loginMode == .cookie {
                cookieModeBody
            } else if let config = loginConfig {
                PlatformLoginWebView(
                    config: config,
                    useDesktopSite: useDesktopSite,
                    reloadTick: reloadTick,
                    manualExtractTick: manualExtractTick,
                    isLoading: $isLoading,
                    statusMessage: $statusMessage,
                    isCookieAuthenticated: { header in
                        appState.engine.isPlatformCookieAuthenticated(
                            pluginId: config.platformId,
                            cookieHeader: header
                        )
                    },
                    onCookieCaptured: { cookie in
                        guard loginMode == .web else { return .failed("已切换登录方式") }
                        return await verifyAndSave(cookie)
                    }
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 920, height: 680)
        .disabled(isVerifying)
        .interactiveDismissDisabled(isVerifying)
        .onAppear {
            if startWithCookie { loginMode = .cookie }
            let cfg = appState.engine.getPlatformLoginConfig(pluginId: plugin.id)
            loginConfig = cfg
            useDesktopSite = cfg.defaultDesktop
            statusMessage = cfg.tip
            cookieDraft = (plugin.userVarsValues["cookie"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            PlatformBadgeView(platformId: plugin.id, size: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text("登录 \(loginConfig?.displayName ?? plugin.name)")
                    .font(.headline)
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            WhaleSegmentedControl(
                segments: LoginMode.allCases.map { WhaleSegment($0.rawValue, symbolName: $0.symbolName) },
                selection: $loginMode,
                value: { segment in
                    LoginMode.allCases.first { $0.rawValue == segment.id } ?? .web
                },
                accessibilityLabel: "登录方式"
            )

            if loginMode == .web {
                WhaleSegmentedControl(
                    segments: [
                        WhaleSegment("移动版", symbolName: "iphone"),
                        WhaleSegment("桌面版", symbolName: "desktopcomputer")
                    ],
                    selection: $useDesktopSite,
                    value: { $0.id == "桌面版" },
                    accessibilityLabel: "站点版本"
                )

                Button("刷新") { reloadTick += 1 }
                    .buttonStyle(.whaleLoading(.secondary, isLoading: isLoading, compact: true))
                    .disabled(isLoading)

                // The single primary action of this sheet: pull the cookie out of the web view.
                Button("提取 Cookie") { manualExtractTick += 1 }
                    .buttonStyle(.whalePrimary(compact: true))
            }

            Button("关闭") { onCancel() }
                .buttonStyle(.whaleSecondary(compact: true))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var cookieModeBody: some View {
        let title = loginConfig?.displayName ?? plugin.name
        let keysHint = loginConfig?.requiredKeysHint ?? "完整登录 Cookie"
        return VStack(alignment: .leading, spacing: 14) {
            Text("按照以下 4 步获取官网 Cookie 后粘贴验证")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("1. 在浏览器登录 \(title) 官网（\(keysHint) 所在域名）")
                Text("2. 打开开发者工具 › 网络 › 任意请求 › 请求头")
                Text("3. 复制完整的 Cookie 字符串")
                Text("4. 粘贴到下方并点击「校验并保存」")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text("必需字段：\(keysHint)")
                .font(.caption.weight(.medium))
                .foregroundStyle(WhaleTheme.accentColor)

            TextEditor(text: $cookieDraft)
                .onChange(of: cookieDraft) { _, _ in failedSnapshot = nil }
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 160)
                .padding(6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                if isVerifying {
                    Text("正在校验登录态…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let failedSnapshot, failedSnapshot == cookieDraft {
                    Button("仍要保存") {
                        Task { await verifyAndSave(failedSnapshot, force: true) }
                    }
                    .buttonStyle(.whaleSecondary)
                }
                Button("校验并保存") {
                    Task { [cookieDraft] in await verifyAndSave(cookieDraft) }
                }
                .buttonStyle(.whaleLoading(.primary, isLoading: isVerifying))
                .disabled(cookieDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isVerifying)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 返回实际提交结果。网页回跳还可能写入新会话，读取到字段时还不能结束检测。
    @MainActor
    private func verifyAndSave(_ snapshot: String, force: Bool = false) async -> AppState.VerifyCookieOutcome {
        guard !isVerifying else { return .failed("正在校验登录信息") }
        isVerifying = true
        failedSnapshot = nil
        statusMessage = force ? "正在保存…" : "正在校验账号…"
        let outcome = await appState.verifyPastedCookie(plugin: plugin, cookie: snapshot, force: force)
        isVerifying = false
        switch outcome {
        case .verified:
            onSaved()
        case .notLoggedIn(let msg):
            if loginMode == .web {
                statusMessage = "已收到网页登录信息，账号校验未通过。可点「提取 Cookie」重试。"
            } else {
                if !force { failedSnapshot = snapshot }
                statusMessage = msg
            }
        case .empty:
            appState.showError("请先粘贴完整 Cookie 字符串再验证")
        case .failed(let message):
            statusMessage = "保存失败：\(message)"
        }
        return outcome
    }
}

private struct PlatformLoginWebView: NSViewRepresentable {
    let config: FfiPlatformLoginConfig
    let useDesktopSite: Bool
    let reloadTick: Int
    let manualExtractTick: Int
    @Binding var isLoading: Bool
    @Binding var statusMessage: String
    let isCookieAuthenticated: (String) -> Bool
    let onCookieCaptured: @MainActor (String) async -> AppState.VerifyCookieOutcome

    private static let mobileUA = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private func targetURL(desktop: Bool) -> URL {
        let raw = desktop ? config.desktopUrl : config.mobileUrl
        return URL(string: raw) ?? URL(string: "https://music.163.com")!
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let webConfig = WKWebViewConfiguration()
        // A non-persistent store per popup keeps prior accounts from leaking into fresh logins.
        webConfig.websiteDataStore = .nonPersistent()
        webConfig.preferences.javaScriptCanOpenWindowsAutomatically = true

        let webView = WKWebView(frame: .zero, configuration: webConfig)
        webView.customUserAgent = useDesktopSite ? Self.desktopUA : Self.mobileUA
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.lastUseDesktopSite = useDesktopSite
        context.coordinator.attach(webView: webView)
        webView.load(URLRequest(url: targetURL(desktop: useDesktopSite)))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastUseDesktopSite != useDesktopSite {
            context.coordinator.lastUseDesktopSite = useDesktopSite
            context.coordinator.attach(webView: webView)
            webView.customUserAgent = useDesktopSite ? Self.desktopUA : Self.mobileUA
            webView.load(URLRequest(url: targetURL(desktop: useDesktopSite)))
            return
        }
        if context.coordinator.lastReloadTick != reloadTick {
            context.coordinator.attach(webView: webView)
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
        var lastUseDesktopSite: Bool?
        private weak var webView: WKWebView?
        private var pollTimer: Timer?
        private var inspection = UUID()
        private var isSubmitting = false
        private var lastAttempt: String?
        private var retryAt: ContinuousClock.Instant?

        // 限于账号校验和音乐请求所需字段，忽略统计字段变化，避免重复提交。
        private static let qqFields: Set<String> = [
            "uin", "wxuin", "p_uin", "qqmusic_uin", "qm_keyst", "qqmusic_key", "login_type", "wxopenid"
        ]
        private static let qqDomainPriority = ["qq.com", "u.y.qq.com", "c.y.qq.com", "y.qq.com"]

        init(parent: PlatformLoginWebView) {
            self.parent = parent
        }

        deinit {
            pollTimer?.invalidate()
        }

        func attach(webView: WKWebView) {
            stopPolling()
            self.webView = webView
            lastReloadTick = parent.reloadTick
            lastManualTick = parent.manualExtractTick
            // Poll every 1.5 s to catch QR/AJAX logins that update cookies without a navigation.
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.inspectCookies(manual: false)
                }
            }
        }

        func stopPolling() {
            pollTimer?.invalidate()
            pollTimer = nil
            // 切换站点或关闭弹窗后，旧的异步读取不能再提交，也不保留上次的快照。
            inspection = UUID()
            webView = nil
            lastAttempt = nil
            retryAt = nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
            triggerAutoLoginDialog(in: webView)
            inspectCookies(manual: false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
        }

        /// Redirects `target="_blank"` / `window.open` login popups into the same WKWebView
        /// so OAuth flows complete inside one modal sheet.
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

        /// Platforms that render login as a modal on the home page receive the shared core auto-click helper.
        private func triggerAutoLoginDialog(in webView: WKWebView) {
            guard !isSubmitting, self.webView === webView,
                  parent.config.autoClickLogin,
                  !parent.config.autoClickScript.isEmpty
            else { return }
            webView.evaluateJavaScript(parent.config.autoClickScript, completionHandler: nil)
        }

        /// 授权中间页和音乐站可能各有同名字段。只使用音乐站会话，站点值优先于父域。
        private func loginHeader(from cookies: [HTTPCookie]) -> String {
            let config = parent.config
            var merged: [String: (priority: Int, value: String)] = [:]
            for cookie in cookies where !cookie.name.isEmpty && !cookie.value.isEmpty {
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let priority: Int
                if config.platformId == "tx" {
                    guard Self.qqFields.contains(cookie.name), cookie.path == "/",
                          let index = Self.qqDomainPriority.firstIndex(of: domain)
                    else { continue }
                    priority = index
                } else {
                    guard config.cookieDomains.isEmpty || config.cookieDomains.contains(where: {
                        domain == $0 || domain.hasSuffix(".\($0)")
                    }) else { continue }
                    priority = 0
                }
                if priority >= (merged[cookie.name]?.priority ?? 0) {
                    merged[cookie.name] = (priority, cookie.value)
                }
            }
            return merged.keys.sorted().compactMap { name in
                merged[name].map { "\(name)=\($0.value)" }
            }.joined(separator: "; ")
        }

        func inspectCookies(manual: Bool) {
            guard !isSubmitting, let webView else { return }
            let current = UUID()
            inspection = current
            let store = webView.configuration.websiteDataStore.httpCookieStore
            Task { @MainActor [weak self] in
                let cookies = await store.allCookies()
                guard let self, self.inspection == current else { return }
                let header = self.loginHeader(from: cookies)
                let isQQ = self.parent.config.platformId == "tx"
                guard !header.isEmpty, self.parent.isCookieAuthenticated(header) || (manual && !isQQ) else {
                    if manual {
                        self.parent.statusMessage = "网页登录信息还未同步完整，完成登录后会自动重试。"
                    }
                    return
                }

                // 新会话立即校验。相同会话只自动补试一次，用户仍可手动重试。
                let changed = self.lastAttempt != header
                if !changed && !manual {
                    guard let retryAt = self.retryAt, ContinuousClock.now >= retryAt else { return }
                }
                self.lastAttempt = header
                self.retryAt = nil
                self.isSubmitting = true
                let outcome = await self.parent.onCookieCaptured(header)
                self.isSubmitting = false
                guard self.inspection == current else { return }
                switch outcome {
                case .verified:
                    self.stopPolling()
                case .notLoggedIn where isQQ && changed && !manual:
                    self.retryAt = .now.advanced(by: .seconds(1))
                default:
                    break
                }
            }
        }
    }
}
