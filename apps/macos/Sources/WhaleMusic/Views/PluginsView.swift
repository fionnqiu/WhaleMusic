import SwiftUI
import WhaleCoreBindings

/// Plugin Hub managing MusicFree-compatible `.js` plugins, remote JSON subscriptions,
/// `userVariables` configuration, and the live Plugin Debug Console + redacted log stream.
/// Embedded inside SettingsView so all source management stays unified.
struct PluginsView: View {
    @Bindable var appState: AppState
    var embeddedInSettings: Bool = false
    @State private var selectedSection: PluginSection = .plugins

    // Install URL / Code modal states
    @State private var pluginURLInput = ""
    @State private var showCodeImportSheet = false
    @State private var pluginCodeInput = ""

    // Subscription states
    @State private var subNameInput = ""
    @State private var subURLInput = ""

    // UserVariables editor sheet
    @State private var editingPluginForVars: FfiPluginMeta?
    @State private var editedUserVars: [String: String] = [:]

    // Debug Console states
    @State private var debugPluginId = ""
    @State private var debugMethod = "search"
    @State private var debugArgsJson = "[\"晴天\", 1, \"music\"]"
    @State private var logFilterPluginId: String?

    enum PluginSection: String, CaseIterable, Identifiable {
        case plugins = "已装音源"
        case subscriptions = "订阅源"
        case console = "调试台与日志"
        var id: String { rawValue }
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
                .frame(width: 320)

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
                case .plugins:
                    installedPluginsView
                case .subscriptions:
                    subscriptionsView
                case .console:
                    debugConsoleView
                }
            }
        }
        .onAppear {
            if debugPluginId.isEmpty {
                debugPluginId = appState.plugins.first?.id ?? ""
            }
        }
        .sheet(isPresented: $showCodeImportSheet) {
            codeImportModal
        }
        .sheet(item: $editingPluginForVars) { plugin in
            userVariablesEditorModal(plugin)
        }
    }

    // MARK: - Installed Plugins
    private var installedPluginsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    TextField("输入单插件 .js URL（支持 HTTPS / GitHub Raw）", text: $pluginURLInput)
                        .textFieldStyle(.roundedBorder)
                    Button("URL 安装") {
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

                if appState.plugins.isEmpty {
                    ContentUnavailableView(
                        "未安装音源插件",
                        systemImage: "puzzlepiece.extension",
                        description: Text("支持导入 MusicFree 社区 `.js` 插件文件或订阅 JSON 链接。")
                    )
                    .padding(36)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(appState.plugins) { plugin in
                            pluginCard(plugin)
                        }
                    }
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
    }

    private func pluginCard(_ plugin: FfiPluginMeta) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Toggle("", isOn: Binding(
                    get: { plugin.enabled },
                    set: { appState.setPluginEnabled(pluginId: plugin.id, enabled: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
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

                    Text("支持搜索: \(plugin.supportedSearchTypes.joined(separator: ", ")) · 能力: \(plugin.capabilities.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if !plugin.userVariables.isEmpty {
                    Button("配置变量 (\(plugin.userVariables.count))") {
                        editedUserVars = plugin.userVarsValues
                        editingPluginForVars = plugin
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("调试") {
                    debugPluginId = plugin.id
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
        }
        .padding(14)
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
    }

    // MARK: - Subscriptions
    private var subscriptionsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("添加远程订阅")
                        .font(.headline)
                    HStack(spacing: 10) {
                        TextField("订阅名称（如 社区合集）", text: $subNameInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                        TextField("订阅 JSON URL", text: $subURLInput)
                            .textFieldStyle(.roundedBorder)
                        Button("添加订阅") {
                            appState.addSubscription(
                                name: subNameInput.isEmpty ? "未命名订阅" : subNameInput,
                                url: subURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            )
                            subNameInput = ""
                            subURLInput = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(subURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("立即同步全部") {
                            Task { await appState.syncSubscriptions() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(appState.subscriptions.isEmpty)
                    }
                }
                .padding(16)
                .whaleGlassCard()

                if appState.subscriptions.isEmpty {
                    ContentUnavailableView("暂无订阅源", systemImage: "tray.full")
                        .padding(32)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(appState.subscriptions) { sub in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(sub.name)
                                        .font(.headline)
                                    Text(sub.url)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    if let synced = sub.lastSyncedAt {
                                        Text("上次同步: \(WhaleFormat.timestamp(synced))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("移除", role: .destructive) {
                                    appState.removeSubscription(sub.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(14)
                            .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
                        }
                    }
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
    }

    // MARK: - Debug Console & Redacted Logs
    private var debugConsoleView: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("单步调试台")
                    .font(.headline)

                Picker("目标插件", selection: $debugPluginId) {
                    ForEach(appState.plugins) { plugin in
                        Text("\(plugin.name) (\(plugin.id))").tag(plugin.id)
                    }
                }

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
                        debugArgsJson = "[{\"id\":\"demo\",\"title\":\"晴天\",\"artist\":\"周杰伦\"}, \"high\"]"
                    case "getLyric":
                        debugArgsJson = "[{\"id\":\"demo\",\"title\":\"晴天\",\"artist\":\"周杰伦\"}]"
                    case "getTopLists":
                        debugArgsJson = "[]"
                    default:
                        break
                    }
                }

                Text("参数 JSON 数组 (argsJson)")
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
            Text("粘贴 MusicFree JS 音源代码")
                .font(.headline)
            TextEditor(text: $pluginCodeInput)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 260)
                .border(Color.secondary.opacity(0.25))
            HStack {
                Spacer()
                Button("取消") { showCodeImportSheet = false }
                Button("安装") {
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
            Text("配置音源变量 — \(plugin.name)")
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
}
