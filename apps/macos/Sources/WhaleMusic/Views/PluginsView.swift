import SwiftUI
import WhaleCoreBindings

/// Source Hub managing built-in platforms (with optional Cookie variables),
/// LX Music custom source scripts (`.js`, priority ordering), and the live
/// Debug Console + redacted log stream.
struct PluginsView: View {
    @Bindable var appState: AppState
    var embeddedInSettings: Bool = false
    @State private var selectedSection: PluginSection = .sources

    // Install URL / Code modal states
    @State private var pluginURLInput = ""
    @State private var showCodeImportSheet = false
    @State private var pluginCodeInput = ""

    // UserVariables editor & WebView login sheets (built-in platform Cookie)
    @State private var editingPluginForVars: FfiPluginMeta?
    @State private var editedUserVars: [String: String] = [:]
    @State private var loginPlugin: FfiPluginMeta?

    // Debug Console states
    @State private var debugPluginId = ""
    @State private var debugMethod = "search"
    @State private var debugArgsJson = "[\"晴天\", 1, \"music\"]"
    @State private var logFilterPluginId: String?

    enum PluginSection: String, CaseIterable, Identifiable {
        case sources = "音源管理"
        case console = "调试台与日志"
        var id: String { rawValue }
    }

    private var selectedDebugPlugin: FfiPluginMeta? {
        appState.plugins.first(where: { $0.id == debugPluginId })
    }

    private var isDebuggingLxSource: Bool {
        selectedDebugPlugin?.sourceKind == "lx_source"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("功能区", selection: $selectedSection) {
                    ForEach(PluginSection.allCases) { sec in
                        Text(sec.rawValue).tag(sec)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                Spacer()

                Button("从本地 .js 导入") {
                    if let url = BookmarkManager.shared.pickPluginJavaScriptFile(),
                       let code = try? String(contentsOf: url, encoding: .utf8) {
                        Task { await appState.installPlugin(fromCode: code, srcUrl: url.absoluteString) }
                    }
                }
                .buttonStyle(.bordered)

                Button("粘贴代码导入") {
                    pluginCodeInput = ""
                    showCodeImportSheet = true
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 24)
            .padding(.top, embeddedInSettings ? 14 : 20)
            .padding(.bottom, 14)

            Divider()

            Group {
                switch selectedSection {
                case .sources:
                    sourcesManagementView
                case .console:
                    debugConsoleView
                }
            }
        }
        .onAppear {
            if debugPluginId.isEmpty {
                debugPluginId = appState.plugins.first?.id ?? ""
                syncDebugDefaults(for: debugPluginId)
            }
        }
        .sheet(isPresented: $showCodeImportSheet) {
            codeImportModal
        }
        .sheet(item: $editingPluginForVars) { plugin in
            userVariablesEditorModal(plugin)
        }
        .sheet(item: $loginPlugin) { plugin in
            PlatformLoginSheet(
                plugin: plugin,
                onCaptured: { capturedCookie in
                    var next = plugin.userVarsValues
                    next["cookie"] = capturedCookie
                    appState.savePluginUserVars(pluginId: plugin.id, vars: next)
                    appState.showToast("已自动获取并保存「\(plugin.name)」登录 Cookie")
                    loginPlugin = nil
                },
                onCancel: {
                    loginPlugin = nil
                }
            )
        }
    }

    // MARK: - Built-in Platforms & LX Custom Sources
    private var sourcesManagementView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. 导入落雪自定义音源
                HStack(spacing: 10) {
                    TextField("输入落雪 (LX Music) 自定义音源 .js 链接（支持 HTTPS / GitHub）", text: $pluginURLInput)
                        .textFieldStyle(.roundedBorder)
                    Button("URL 导入") {
                        let url = pluginURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !url.isEmpty else { return }
                        Task {
                            await appState.installPlugin(fromUrl: url)
                            pluginURLInput = ""
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pluginURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(14)
                .whaleGlassCard()

                // 2. 内置平台（元数据发现 + 可选 Cookie + 免费直链兜底）
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("内置平台")
                            .font(.headline)
                        Text("负责搜索聚合、榜单歌单与双语歌词；配置本人 Cookie 后可提升音质与账号权益")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复内置平台") {
                        appState.restoreBuiltinPlugins()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if appState.builtinPlatforms.isEmpty {
                    ContentUnavailableView(
                        "未启用内置平台",
                        systemImage: "waveform.circle",
                        description: Text("点击右上角「恢复内置平台」重新启用网易云音乐、QQ 音乐、酷狗音乐与酷我音乐。")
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

                // 3. 落雪 (LX) 自定义音源（按优先级顺序自动故障转移）
                VStack(alignment: .leading, spacing: 2) {
                    Text("落雪 (LX) 自定义音源")
                        .font(.headline)
                    Text("播放时优先按从上到下的优先级顺序取链并自动故障转移，全部失败后回退内置平台")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                if appState.lxSources.isEmpty {
                    ContentUnavailableView(
                        "尚未导入落雪自定义音源",
                        systemImage: "puzzlepiece.extension",
                        description: Text("支持从本地 .js 文件、代码粘贴或在线 URL 导入标准落雪 (LX Music) 自定义音源脚本。")
                    )
                    .padding(28)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    let ordered = appState.lxSources
                    LazyVStack(spacing: 10) {
                        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, source in
                            lxSourceCard(source, index: index, total: ordered.count, all: ordered)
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
            Toggle("", isOn: Binding(
                get: { plugin.enabled },
                set: { appState.setPluginEnabled(pluginId: plugin.id, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(plugin.name)
                        .font(.headline)
                    Text(platformDisplayName(plugin.id))
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(WhaleTheme.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(WhaleTheme.accentColor)
                    if hasCookie(plugin) {
                        Text("已登录")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.green.opacity(0.16), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text("支持：全源搜索、榜单、推荐歌单、双语歌词、免费/Cookie 直链")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if hasCookie(plugin) {
                Button("重新登录") {
                    loginPlugin = plugin
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("退出") {
                    var next = plugin.userVarsValues
                    next["cookie"] = ""
                    appState.savePluginUserVars(pluginId: plugin.id, vars: next)
                    appState.showToast("已退出「\(plugin.name)」账号")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Button("登录账号") {
                    loginPlugin = plugin
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if !plugin.userVariables.isEmpty {
                Button("配置 Cookie") {
                    editedUserVars = plugin.userVarsValues
                    editingPluginForVars = plugin
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button("调试") {
                debugPluginId = plugin.id
                syncDebugDefaults(for: plugin.id)
                selectedSection = .console
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive, action: {
                appState.removePlugin(pluginId: plugin.id)
            }) {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
    }

    private func lxSourceCard(_ plugin: FfiPluginMeta, index: Int, total: Int, all: [FfiPluginMeta]) -> some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { plugin.enabled },
                set: { appState.setPluginEnabled(pluginId: plugin.id, enabled: $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("#\(index + 1)")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(WhaleTheme.accentColor)
                    Text(plugin.name)
                        .font(.headline)
                    Text("v\(plugin.version)")
                        .font(.caption.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                    if let author = plugin.author, !author.isEmpty {
                        Text("by \(author)")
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
                        Text("支持平台：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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

            Spacer()

            Button(action: {
                var ids = all.map(\.id)
                guard index > 0 else { return }
                ids.swapAt(index, index - 1)
                appState.reorderLxSources(orderedIds: ids)
            }) {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(index == 0)
            .help("提高优先级")

            Button(action: {
                var ids = all.map(\.id)
                guard index + 1 < total else { return }
                ids.swapAt(index, index + 1)
                appState.reorderLxSources(orderedIds: ids)
            }) {
                Image(systemName: "arrow.down")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(index + 1 >= total)
            .help("降低优先级")

            Button("调试") {
                debugPluginId = plugin.id
                syncDebugDefaults(for: plugin.id)
                selectedSection = .console
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive, action: {
                appState.removePlugin(pluginId: plugin.id)
            }) {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
    }

    // MARK: - Debug Console & Redacted Logs
    private var debugConsoleView: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("单步调试台")
                    .font(.headline)

                Picker("目标音源", selection: $debugPluginId) {
                    ForEach(appState.plugins) { plugin in
                        Text("\(plugin.name) (\(plugin.id))").tag(plugin.id)
                    }
                }
                .onChange(of: debugPluginId) { _, newId in
                    syncDebugDefaults(for: newId)
                }

                if isDebuggingLxSource {
                    Picker("动作", selection: $debugMethod) {
                        Text("musicUrl").tag("musicUrl")
                        Text("lyric").tag("lyric")
                        Text("pic").tag("pic")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: debugMethod) { _, method in
                        let platformCode = selectedDebugPlugin?.lxSupportedPlatforms.first ?? "wy"
                        if method == "musicUrl" {
                            debugArgsJson = "[\"\(platformCode)\", {\"type\":\"320k\",\"musicInfo\":{\"songmid\":\"186016\",\"name\":\"晴天\",\"singer\":\"周杰伦\"}}]"
                        } else {
                            debugArgsJson = "[\"\(platformCode)\", {\"musicInfo\":{\"songmid\":\"186016\",\"name\":\"晴天\",\"singer\":\"周杰伦\"}}]"
                        }
                    }
                } else {
                    Picker("方法", selection: $debugMethod) {
                        Text("search").tag("search")
                        Text("getMediaSource").tag("getMediaSource")
                        Text("getLyric").tag("getLyric")
                        Text("getTopLists").tag("getTopLists")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: debugMethod) { _, method in
                        switch method {
                        case "search":
                            debugArgsJson = "[\"晴天\", 1, \"music\"]"
                        case "getMediaSource":
                            debugArgsJson = "[{\"id\":\"186016\",\"title\":\"晴天\",\"artist\":\"周杰伦\"}, \"high\"]"
                        case "getLyric":
                            debugArgsJson = "[{\"id\":\"186016\",\"title\":\"晴天\",\"artist\":\"周杰伦\"}]"
                        case "getTopLists":
                            debugArgsJson = "[]"
                        default:
                            break
                        }
                    }
                }

                Text("参数 JSON (argsJson)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $debugArgsJson)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 88)
                    .padding(6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

                HStack {
                    Button(action: {
                        Task {
                            await appState.runPluginDebug(
                                pluginId: debugPluginId,
                                method: debugMethod,
                                argsJson: debugArgsJson
                            )
                        }
                    }) {
                        Label("执行调试", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(debugPluginId.isEmpty || appState.isDebuggingPlugin)

                    if appState.isDebuggingPlugin {
                        ProgressView().controlSize(.small)
                    }
                }

                if let res = appState.debugResult {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(res.ok ? "执行成功" : "执行失败", systemImage: res.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(res.ok ? .green : .red)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("耗时 \(res.durationMs) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        ScrollView {
                            Text(res.rawJson ?? res.error ?? "(无输出)")
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 220)
                        .padding(8)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                Spacer()
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .whaleGlassCard()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("脱敏运行日志")
                        .font(.headline)
                    Spacer()
                    Picker("筛选", selection: $logFilterPluginId) {
                        Text("全部").tag(String?.none)
                        ForEach(appState.plugins) { plugin in
                            Text(plugin.name).tag(Optional(plugin.id))
                        }
                    }
                    .frame(width: 140)
                    .onChange(of: logFilterPluginId) { _, val in
                        appState.refreshLogs(pluginId: val)
                    }

                    Button(action: { appState.refreshLogs(pluginId: logFilterPluginId) }) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(appState.pluginLogs) { log in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(WhaleFormat.timestamp(log.timestampMs))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text("[\(log.level.uppercased())]")
                                        .font(.caption2.monospaced().bold())
                                        .foregroundStyle(log.level == "error" ? .red : .accentColor)
                                    Text(log.pluginId)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(log.message)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .padding(16)
            .frame(width: 390)
            .whaleGlassCard()
        }
        .padding(24)
        .padding(.bottom, 86)
    }

    // MARK: - Modals
    private var codeImportModal: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴落雪 (LX Music) 自定义音源代码")
                .font(.headline)
            TextEditor(text: $pluginCodeInput)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 260)
                .border(Color.secondary.opacity(0.25))
            HStack {
                Spacer()
                Button("取消") { showCodeImportSheet = false }
                Button("导入") {
                    let code = pluginCodeInput
                    showCodeImportSheet = false
                    Task { await appState.installPlugin(fromCode: code, srcUrl: nil) }
                }
                .buttonStyle(.borderedProminent)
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
                .buttonStyle(.bordered)
                Spacer()
                Button("取消") { editingPluginForVars = nil }
                Button("保存") {
                    appState.savePluginUserVars(pluginId: plugin.id, vars: editedUserVars)
                    editingPluginForVars = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func syncDebugDefaults(for pluginId: String) {
        guard let target = appState.plugins.first(where: { $0.id == pluginId }) else { return }
        if target.sourceKind == "lx_source" {
            debugMethod = "musicUrl"
            let code = target.lxSupportedPlatforms.first ?? "wy"
            debugArgsJson = "[\"\(code)\", {\"type\":\"320k\",\"musicInfo\":{\"songmid\":\"186016\",\"name\":\"晴天\",\"singer\":\"周杰伦\"}}]"
        } else {
            debugMethod = "search"
            debugArgsJson = "[\"晴天\", 1, \"music\"]"
        }
    }

    private func hasCookie(_ plugin: FfiPluginMeta) -> Bool {
        !(plugin.userVarsValues["cookie"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private func platformDisplayName(_ code: String) -> String {
        switch code.lowercased() {
        case "wy": return "网易云"
        case "tx": return "QQ"
        case "kg": return "酷狗"
        case "kw": return "酷我"
        case "mg": return "咪咕"
        default: return code
        }
    }
}
