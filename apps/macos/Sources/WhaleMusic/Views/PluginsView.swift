import SwiftUI
import WhaleCoreBindings

/// 音源中心视图（与 HarmonyOS 7 精简评分优先版对齐）：
/// - 统一按各平台动态评分自动排序，移除已过时的手动上下优先级排序与调试台；
/// - 列表顶部保留唯一「音源评分」入口卡片，点击平滑进入三平台互斥手风琴评分页；
/// - 支持内置平台启停/账号登录/Cookie 配置，以及落雪（LX）自定义音源导入、在线更新、启停与删除。
struct PluginsView: View {
    @Bindable var appState: AppState
    var embeddedInSettings: Bool = false

    @State private var showSourceScores = false
    @State private var showResetScoresConfirm = false

    // Install URL / Code modal states
    @State private var pluginURLInput = ""
    @State private var showCodeImportSheet = false
    @State private var pluginCodeInput = ""

    // UserVariables editor & WebView login sheets (built-in platform Cookie)
    @State private var editingPluginForVars: FfiPluginMeta?
    @State private var editedUserVars: [String: String] = [:]
    @State private var loginPlugin: FfiPluginMeta?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            topActionBar

            Divider()

            // 主列表与评分详情页之间采用非对称平滑切页过渡
            ZStack {
                if showSourceScores {
                    SourceScoresView(appState: appState, showResetConfirm: $showResetScoresConfirm)
                        .id("source-scores")
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .opacity.combined(with: .offset(x: 22)),
                                    removal: .opacity.combined(with: .offset(x: 16))
                                )
                        )
                } else {
                    sourcesManagementView
                        .id("sources-list")
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .asymmetric(
                                    insertion: .opacity.combined(with: .offset(x: -16)),
                                    removal: .opacity
                                )
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(
                WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition),
                value: showSourceScores
            )
        }
        .sheet(isPresented: $showCodeImportSheet) {
            codeImportModal
        }
        .sheet(item: $editingPluginForVars) { plugin in
            // Cookie 编辑与网页登录共用验证入口，避免直接覆盖有效凭据。
            if plugin.userVariables.contains(where: { $0.key == "cookie" }) {
                PlatformLoginSheet(
                    plugin: plugin,
                    onSaved: { editingPluginForVars = nil },
                    onCancel: { editingPluginForVars = nil },
                    startWithCookie: true
                )
                .environment(appState)
            } else {
                userVariablesEditorModal(plugin)
            }
        }
        .sheet(item: $loginPlugin) { plugin in
            PlatformLoginSheet(
                plugin: plugin,
                onSaved: { loginPlugin = nil },
                onCancel: {
                    loginPlugin = nil
                }
            )
            .environment(appState)
        }
    }

    // MARK: - Top Action Bar
    private var topActionBar: some View {
        HStack(spacing: 12) {
            if showSourceScores {
                Button {
                    withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                        showSourceScores = false
                    }
                } label: {
                    Label("返回", systemImage: "chevron.left")
                }
                .buttonStyle(.whaleSecondary(compact: true))

                HStack(spacing: 6) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WhaleTheme.accentColor)
                    Text("音源评分")
                        .font(WhaleTypography.sectionTitle)
                        .tracking(WhaleTypography.sectionTitleTracking)
                }

                Spacer()

                Button {
                    appState.refreshSourceScores()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.whaleSecondary(compact: true))

                Button(role: .destructive) {
                    showResetScoresConfirm = true
                } label: {
                    Label("重置评分", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.whaleDestructive(compact: true))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(WhaleTheme.accentColor)
                    Text("音源中心")
                        .font(WhaleTypography.sectionTitle)
                        .tracking(WhaleTypography.sectionTitleTracking)
                    Text("管理内置平台、落雪自定义音源与动态评分")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if appState.isUpdatingLxSources {
                    ProgressView()
                        .controlSize(.small)
                    Text("更新中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("更新") {
                    Task { await appState.updateBuiltinLxSources() }
                }
                .buttonStyle(.whaleLoading(.secondary, isLoading: appState.isUpdatingLxSources))
                .help("在线更新内置落雪音源")

                Button("恢复默认") {
                    appState.restoreBuiltinLxSources()
                }
                .buttonStyle(.whaleSecondary)
                .help("恢复被删除的内置落雪音源")

                Button("选择本地 .js 文件") {
                    if let url = BookmarkManager.shared.pickPluginJavaScriptFile(),
                       let code = try? String(contentsOf: url, encoding: .utf8) {
                        Task { await appState.installPlugin(fromCode: code, srcUrl: url.absoluteString) }
                    }
                }
                .buttonStyle(.whaleSecondary)

                Button("粘贴 JS 代码") {
                    pluginCodeInput = ""
                    showCodeImportSheet = true
                }
                .buttonStyle(.whaleSecondary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, embeddedInSettings ? 14 : 20)
        .padding(.bottom, 14)
    }

    // MARK: - Built-in Platforms & LX Custom Sources
    private var sourcesManagementView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 0. 唯一音源动态评分入口卡片（与鸿蒙端保持一致：置顶卡片，点进三平台互斥手风琴页）
                Button {
                    appState.refreshSourceScores()
                    withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                        showSourceScores = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(WhaleTheme.accentColor)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("音源评分")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("按网易云、QQ、酷狗三大平台查看各音源综合评分与排序")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 8)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .whaleGlassCard(interactive: true)

                // 1. 导入落雪自定义音源（与鸿蒙端对齐，仅保留单 .js 链接导入，移除已废弃的批量订阅按钮）
                VStack(alignment: .leading, spacing: 8) {
                    Text("导入落雪自定义音源")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 10) {
                        TextField("粘贴落雪 .js 音源链接…", text: $pluginURLInput)
                            .textFieldStyle(.roundedBorder)
                        Button("导入链接") {
                            let url = pluginURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !url.isEmpty else { return }
                            Task {
                                await appState.installPlugin(fromUrl: url)
                                pluginURLInput = ""
                            }
                        }
                        .buttonStyle(.whalePrimary)
                        .disabled(pluginURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(14)
                .whaleGlassCard()

                // 2. 内置平台（元数据发现 + 可选 Cookie + 免费直链兜底）
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("基准信息平台")
                            .font(.headline)
                        Text("负责搜索聚合、榜单歌单与双语歌词；登录账号或配置 Cookie 后可同步云端歌单与会员权益")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复默认") {
                        appState.restoreBuiltinPlugins()
                    }
                    .buttonStyle(.whaleSecondary(compact: true))
                }

                if appState.builtinPlatforms.isEmpty {
                    ContentUnavailableView(
                        "未启用内置平台",
                        systemImage: "waveform.circle",
                        description: Text("点击右上角「恢复默认」重新启用网易云音乐、QQ 音乐与酷狗音乐。")
                    )
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(appState.builtinPlatforms) { platform in
                            builtinPlatformCard(platform)
                        }
                    }
                }

                // 3. 落雪 (LX) 自定义音源（按各平台动态评分由高到低自动选取，不再手动调优先级）
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("落雪音源（\(appState.lxSources.count)）")
                            .font(.headline)
                        Text("播放时自动按各平台动态评分由高到低选取并故障转移，全部失败后回退内置平台")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.top, 4)

                if appState.lxSources.isEmpty {
                    ContentUnavailableView(
                        "暂无落雪音源",
                        systemImage: "puzzlepiece.extension",
                        description: Text("点击「恢复默认」或从链接/本地文件导入自定义音源")
                    )
                    .padding(28)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(appState.lxSources) { source in
                            lxSourceCard(source)
                        }
                    }
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
    }

    private func builtinPlatformCard(_ plugin: FfiPluginMeta) -> some View {
        HStack(spacing: 12) {
            PlatformBadgeView(platformId: plugin.id, size: 38)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(platformDisplayName(plugin.id))
                        .font(.headline)
                    if appState.isPlatformLoggedIn(plugin.id) {
                        Text("已登录")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.green.opacity(0.16), in: Capsule())
                            .foregroundStyle(.green)
                    } else if hasCookie(plugin) {
                        Text("已配置凭证")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
                Text("支持：全源搜索、榜单、推荐歌单、双语歌词、免费/Cookie 直链")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if PlatformIdentity.loginUnsupportedIds.contains(plugin.id) {
                Text("暂不支持账号登录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if appState.isPlatformLoggedIn(plugin.id) {
                Button("重新登录") {
                    loginPlugin = plugin
                }
                .buttonStyle(.whaleSecondary(compact: true))

                Button("退出", role: .destructive) {
                    Task { await appState.logoutPlatform(plugin.id) }
                }
                .buttonStyle(.whaleDestructive(compact: true))
            } else {
                Button("登录账号") {
                    loginPlugin = plugin
                }
                .buttonStyle(.whaleSecondary(compact: true))
            }

            if !plugin.userVariables.isEmpty {
                Button("配置 Cookie") {
                    editedUserVars = plugin.userVarsValues
                    editingPluginForVars = plugin
                }
                .buttonStyle(.whaleSecondary(compact: true))
            }

            Toggle("", isOn: Binding(
                get: { plugin.enabled },
                set: { appState.setPluginEnabled(pluginId: plugin.id, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
        }
        .padding(14)
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
    }

    private func lxSourceCard(_ plugin: FfiPluginMeta) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(plugin.name)
                        .font(.headline)
                        .foregroundStyle(plugin.enabled ? .primary : .secondary)
                    Text("v\(plugin.version)")
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                    if let author = plugin.author, !author.isEmpty {
                        Text("· \(author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if plugin.lxSupportedPlatforms.isEmpty {
                    Text("未声明支持平台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 6) {
                        ForEach(plugin.lxSupportedPlatforms, id: \.self) { code in
                            Text(platformDisplayName(code))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(WhaleTheme.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(WhaleTheme.accentColor)
                        }
                    }
                }
            }
            .opacity(plugin.enabled ? 1.0 : 0.72)

            Spacer()

            Toggle("", isOn: Binding(
                get: { plugin.enabled },
                set: { appState.setPluginEnabled(pluginId: plugin.id, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)

            Button(role: .destructive, action: {
                appState.removePlugin(pluginId: plugin.id)
            }) {
                Image(systemName: "trash")
            }
            .buttonStyle(.whaleDestructive(compact: true))
            .help("删除此音源")
        }
        .padding(14)
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
    }

    // MARK: - Modals
    private var codeImportModal: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴落雪 (LX Music) 自定义音源脚本代码")
                .font(.headline)
            TextEditor(text: $pluginCodeInput)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 260)
                .border(Color.secondary.opacity(0.25))
            HStack {
                Spacer()
                Button("取消") { showCodeImportSheet = false }
                    .buttonStyle(.whaleSecondary)
                Button("校验并导入代码") {
                    let code = pluginCodeInput
                    showCodeImportSheet = false
                    Task { await appState.installPlugin(fromCode: code, srcUrl: nil) }
                }
                .buttonStyle(.whalePrimary)
                .disabled(pluginCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func userVariablesEditorModal(_ plugin: FfiPluginMeta) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("配置平台变量 — \(plugin.name)")
                .font(.headline)
            ForEach(plugin.userVariables, id: \.key) { spec in
                VStack(alignment: .leading, spacing: 4) {
                    Text(spec.name)
                        .font(.subheadline.weight(.medium))
                    if let hint = spec.hint, !hint.isEmpty {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    let binding = Binding(
                        get: { editedUserVars[spec.key] ?? "" },
                        set: { editedUserVars[spec.key] = $0 }
                    )
                    if spec.secret {
                        SecureField(spec.key, text: binding)
                            .textFieldStyle(.roundedBorder)
                    } else {
                        TextField(spec.key, text: binding)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            HStack {
                Button("网页登录自动获取") {
                    editingPluginForVars = nil
                    loginPlugin = plugin
                }
                .buttonStyle(.whaleSecondary)
                Spacer()
                Button("取消") { editingPluginForVars = nil }
                    .buttonStyle(.whaleSecondary)
                Button("保存") {
                    appState.savePluginUserVars(pluginId: plugin.id, vars: editedUserVars)
                    editingPluginForVars = nil
                }
                .buttonStyle(.whalePrimary)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func hasCookie(_ plugin: FfiPluginMeta) -> Bool {
        !(plugin.userVarsValues["cookie"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private func platformDisplayName(_ code: String) -> String {
        PlatformIdentity.displayName(code)
    }
}
