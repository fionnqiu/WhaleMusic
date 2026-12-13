import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import WhaleCoreBindings

/// Unified application preferences.
///
/// Each `SettingsTab` answers exactly one question (appearance and about are separate
/// destinations), and every tab is a native `Form` + `Section` + `LabeledContent` tree so label
/// columns align without hand-tuned widths. Switching tabs cross-fades with a small slide on a
/// critically damped spring; under `accessibilityReduceMotion` it is a plain cross-fade.
struct SettingsView: View {
    @Bindable var appState: AppState

    @State private var peerPairingInput = ""
    @State private var showBackupPassphraseSheet = false
    @State private var isExportingBackup = true
    @State private var backupPassphrase = ""
    @State private var showClearCacheConfirm = false
    @State private var loginPlugin: FfiPluginMeta?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Download filename presets shared with the HarmonyOS download settings.
    private let templatePresets: [(template: String, label: String)] = [
        ("{artist} - {title}.{ext}", "歌手 - 歌名"),
        ("{title} - {artist}.{ext}", "歌名 - 歌手"),
        ("{album}/{artist} - {title}.{ext}", "专辑 / 歌手 - 歌名")
    ]

    private let cacheBytePresets: [UInt64] = [
        256 * 1024 * 1024,
        512 * 1024 * 1024,
        1024 * 1024 * 1024,
        2 * 1024 * 1024 * 1024,
        5 * 1024 * 1024 * 1024
    ]

    private let cacheTrackPresets: [UInt32] = [30, 50, 100, 200, 500]

    private var settingsSegments: [WhaleSegment] {
        SettingsTab.allCases.map(\.segment)
    }

    var body: some View {
        VStack(spacing: 0) {
            navigationBar

            Divider()

            contentStage
        }
        .sheet(isPresented: $showBackupPassphraseSheet) {
            backupPassphraseModal
        }
        .sheet(item: $loginPlugin) { plugin in
            PlatformLoginSheet(
                plugin: plugin,
                onSaved: { loginPlugin = nil },
                onCancel: { loginPlugin = nil }
            )
            .environment(appState)
        }
        .alert("清空播放缓存", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { appState.clearStreamCache() }
        } message: {
            Text("确定清空已缓存的音频文件吗？之后收听需重新联网加载。")
        }
    }

    // MARK: - Navigation

    /// Settings navigation bar. The brand lockup lives in the sidebar, so this bar only carries
    /// the page title plus the destination selector — the seven segments need the room.
    private var navigationBar: some View {
        HStack(spacing: 16) {
            Text("设置")
                .font(WhaleTypography.pageTitle)
                .tracking(WhaleTypography.pageTitleTracking)

            Spacer(minLength: 12)

            // Seven icon + title segments can outgrow a narrow window. Prefer the plain control
            // so it stays trailing-aligned, and only fall back to a horizontally scrollable
            // track when it genuinely does not fit.
            ViewThatFits(in: .horizontal) {
                settingsTabPicker
                ScrollView(.horizontal, showsIndicators: false) {
                    settingsTabPicker
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var settingsTabPicker: some View {
        WhaleSegmentedControl(
            segments: settingsSegments,
            selection: $appState.selectedSettingsTab,
            // Segments carry the enum case name as identity (see `SettingsTab.segment`), so a
            // reworded title can never make the control fall back to a different destination.
            value: { segment in
                SettingsTab.allCases.first { String(describing: $0) == segment.id } ?? .plugins
            },
            accessibilityLabel: "设置分区",
            prominent: true
        )
    }

    /// Tab content with a transition. `.id(...)` forces a new view identity per tab so the
    /// asymmetric transition actually runs; the selection change arrives inside the segmented
    /// control's spring transaction, which is what makes the swap interruptible.
    private var contentStage: some View {
        ZStack {
            tabContent
                .id(appState.selectedSettingsTab)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: 18)),
                            removal: .opacity
                        )
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(
            WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition),
            value: appState.selectedSettingsTab
        )
    }

    @ViewBuilder
    private var tabContent: some View {
        switch appState.selectedSettingsTab {
        case .plugins:
            PluginsView(appState: appState, embeddedInSettings: true)
        case .accounts:
            formTab { accountsForm }
        case .playback:
            formTab { playbackForm }
        case .storageLyrics:
            formTab {
                downloadForm
                cacheForm
                macOSLyricsForm
            }
        case .syncBackup:
            formTab {
                lanSyncForm
                backupForm
            }
        case .appearance:
            formTab { appearanceForm }
        case .about:
            formTab { aboutForm }
        }
    }

    /// Fixed one-line wayfinding header plus a native grouped `Form` that owns its own scrolling.
    private func formTab<Content: View>(@ViewBuilder _ sections: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: appState.selectedSettingsTab.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WhaleTheme.accentColor)
                Text(appState.selectedSettingsTab.rawValue)
                    .font(WhaleTypography.sectionTitle)
                    .tracking(WhaleTypography.sectionTitleTracking)
                Text(appState.selectedSettingsTab.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)

            Divider()

            Form {
                sections()
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - Platform Accounts

    @ViewBuilder
    private var accountsForm: some View {
        Section {
            // The refresh control sits directly above the rows it refreshes.
            LabeledContent {
                Button("刷新账号") {
                    Task { await appState.refreshPlatformAccounts() }
                }
                .buttonStyle(
                    .whaleLoading(.secondary, isLoading: appState.isRefreshingAccounts, compact: true)
                )
            } label: {
                Text("账号状态")
            }

            if appState.builtinPlatforms.isEmpty {
                ContentUnavailableView(
                    "未启用内置平台",
                    systemImage: "waveform.circle",
                    description: Text("请前往「音源中心」恢复内置平台。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            } else {
                ForEach(appState.builtinPlatforms) { plugin in
                    accountRow(plugin)
                }
            }
        } header: {
            Text("平台账号")
        } footer: {
            Text("登录后同步头像资料与云端歌单，并提升音质与账号权益；VIP 状态以内核严格校验结果为准")
        }
    }

    private func accountRow(_ plugin: FfiPluginMeta) -> some View {
        let account = appState.account(for: plugin.id)
        let loggedIn = account?.loggedIn ?? false
        let supportsLogin = !PlatformIdentity.loginUnsupportedIds.contains(plugin.id)

        return HStack(spacing: 12) {
            PlatformBadgeView(platformId: plugin.id, size: 34)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(PlatformIdentity.displayName(plugin.id))
                        .font(WhaleTypography.rowLabel)
                    if !plugin.enabled {
                        Text("已关闭")
                            .font(WhaleTypography.badge)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if loggedIn, account?.isVip == true {
                        Text(account?.vipLabel ?? "VIP")
                            .font(WhaleTypography.badge)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }

                if !supportsLogin {
                    Text("暂不支持账号登录")
                        .font(WhaleTypography.rowFootnote)
                        .foregroundStyle(.secondary)
                } else if loggedIn {
                    Text("\(account?.nickname ?? "已登录账号")\(account?.userId.map { " · ID \($0)" } ?? "")")
                        .font(WhaleTypography.rowFootnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("未登录")
                        .font(WhaleTypography.rowFootnote)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if supportsLogin {
                if loggedIn {
                    Button("重新登录") { loginPlugin = plugin }
                        .buttonStyle(.whaleSecondary(compact: true))
                    // Signing out is irreversible for the stored credential, so it is destructive.
                    Button("退出登录", role: .destructive) {
                        Task { await appState.logoutPlatform(plugin.id) }
                    }
                    .buttonStyle(.whaleDestructive(compact: true))
                } else {
                    // Only one primary action per screen: a row that can log in is the primary.
                    Button("登录账号") { loginPlugin = plugin }
                        .buttonStyle(.whalePrimary(compact: true))
                        .disabled(!plugin.enabled)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Playback & Smart Fallback

    @ViewBuilder
    private var playbackForm: some View {
        Section {
            LabeledContent("播放音质") {
                Picker("播放音质", selection: Binding(
                    get: { appState.settings.preferredQuality },
                    set: {
                        appState.settings.preferredQuality = $0
                        appState.saveSettings()
                    }
                )) {
                    ForEach(FfiAudioQuality.allCases) { q in
                        Text(q.displayName).tag(q)
                    }
                }
                .labelsHidden()
            }

            LabeledContent("音质回退策略") {
                Picker("音质回退策略", selection: Binding(
                    get: { appState.settings.fallbackPolicy },
                    set: {
                        appState.settings.fallbackPolicy = $0
                        appState.saveSettings()
                    }
                )) {
                    ForEach(FfiFallbackPolicy.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .labelsHidden()
            }

            LabeledContent("当前策略") {
                Text(appState.settings.fallbackPolicy.explanation)
                    .font(WhaleTypography.rowFootnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }

            Toggle("优先播放本地与已下载曲目", isOn: Binding(
                get: { appState.settings.preferLocalPlayback },
                set: {
                    appState.settings.preferLocalPlayback = $0
                    appState.saveSettings()
                }
            ))
        } header: {
            Text("播流与智能换源")
        } footer: {
            Text("存在已下载或本地扫描匹配文件时免流量播放")
        }
    }

    // MARK: - Download

    @ViewBuilder
    private var downloadForm: some View {
        Section {
            LabeledContent("默认下载音质") {
                Picker("默认下载音质", selection: Binding(
                    get: { appState.settings.downloadQuality },
                    set: {
                        appState.settings.downloadQuality = $0
                        appState.saveSettings()
                    }
                )) {
                    ForEach(FfiAudioQuality.allCases) { q in
                        Text(q.displayName).tag(q)
                    }
                }
                .labelsHidden()
            }

            LabeledContent("下载保存目录") {
                HStack(spacing: 8) {
                    Text(appState.settings.downloadDir)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("选择目录") {
                        if let url = BookmarkManager.shared.pickDirectory(
                            title: "选择下载保存目录",
                            prompt: "授权",
                            persistAsDownloadDir: true
                        ) {
                            appState.settings.downloadDir = url.path
                            appState.saveSettings()
                        }
                    }
                    .buttonStyle(.whaleSecondary(compact: true))
                }
            }

            LabeledContent("文件命名格式") {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(templatePresets, id: \.template) { preset in
                            Button {
                                appState.settings.filenameTemplate = preset.template
                                appState.saveSettings()
                            } label: {
                                if appState.settings.filenameTemplate == preset.template {
                                    Label(preset.label, systemImage: "checkmark")
                                } else {
                                    Text(preset.label)
                                }
                            }
                        }
                    } label: {
                        Text(templateDisplayLabel)
                            .font(.subheadline)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    TextField("{artist} - {title}.{ext}", text: Binding(
                        get: { appState.settings.filenameTemplate },
                        set: {
                            appState.settings.filenameTemplate = $0
                            appState.saveSettings()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 200, maxWidth: 300)
                }
            }

            LabeledContent("并发下载数") {
                Stepper(
                    "\(appState.settings.maxConcurrentDownloads) 路并发",
                    value: Binding(
                        get: { Int(appState.settings.maxConcurrentDownloads) },
                        set: {
                            appState.settings.maxConcurrentDownloads = UInt32($0)
                            appState.saveSettings()
                        }
                    ),
                    in: 1...5
                )
                .fixedSize()
            }

            Toggle("同步生成同名 .lrc 歌词文件", isOn: Binding(
                get: { appState.settings.writeSiblingLrc },
                set: {
                    appState.settings.writeSiblingLrc = $0
                    appState.saveSettings()
                }
            ))
        } header: {
            Text("下载设置")
        } footer: {
            Text("下载完成后同步保存同名 .lrc 歌词文件")
        }
    }

    private var templateDisplayLabel: String {
        templatePresets.first { $0.template == appState.settings.filenameTemplate }?.label ?? "自定义模板"
    }

    // MARK: - Cache

    @ViewBuilder
    private var cacheForm: some View {
        Section {
            LabeledContent("缓存占用") {
                Text(
                    appState.settings.streamCacheLimitMode == .count
                        ? "已缓存 \(appState.streamCacheTrackCount) 首 / 上限 \(appState.settings.streamCacheMaxTracks) 首 · \(WhaleFormat.bytes(appState.streamCacheBytes))"
                        : "已用 \(WhaleFormat.bytes(appState.streamCacheBytes)) / 上限 \(WhaleFormat.cacheCapLabel(bytes: appState.settings.streamCacheMaxBytes))"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            LabeledContent("缓存限制方式") {
                WhaleSegmentedControl(
                    segments: [
                        WhaleSegment(FfiStreamCacheLimitMode.bytes.displayName, symbolName: "internaldrive"),
                        WhaleSegment(FfiStreamCacheLimitMode.count.displayName, symbolName: "music.note.list")
                    ],
                    selection: Binding(
                        get: { appState.settings.streamCacheLimitMode },
                        set: {
                            appState.settings.streamCacheLimitMode = $0
                            appState.saveSettings()
                        }
                    ),
                    value: { segment in
                        segment.id == FfiStreamCacheLimitMode.bytes.displayName ? .bytes : .count
                    },
                    accessibilityLabel: "缓存限制方式"
                )
            }

            if appState.settings.streamCacheLimitMode == .count {
                LabeledContent("最大缓存歌曲数") {
                    Picker("最大缓存歌曲数", selection: Binding(
                        get: { appState.settings.streamCacheMaxTracks },
                        set: {
                            appState.settings.streamCacheMaxTracks = $0
                            appState.saveSettings()
                        }
                    )) {
                        ForEach(cacheTrackPresets, id: \.self) { count in
                            Text("\(count) 首").tag(count)
                        }
                    }
                    .labelsHidden()
                }
            } else {
                LabeledContent("最大缓存空间") {
                    Picker("最大缓存空间", selection: Binding(
                        get: { appState.settings.streamCacheMaxBytes },
                        set: {
                            appState.settings.streamCacheMaxBytes = $0
                            appState.saveSettings()
                        }
                    )) {
                        ForEach(cacheBytePresets, id: \.self) { bytes in
                            Text(WhaleFormat.cacheCapLabel(bytes: bytes)).tag(bytes)
                        }
                    }
                    .labelsHidden()
                }
            }

            LabeledContent("清空已缓存音频") {
                // Irreversible, so it gets a destructive role *and* a confirmation dialog.
                Button("清空缓存", role: .destructive) { showClearCacheConfirm = true }
                    .buttonStyle(.whaleDestructive(compact: true))
            }
        } header: {
            Text("播放缓存")
        } footer: {
            Text("播放过的歌曲将自动缓存，再次收听无需联网")
        }
    }

    // MARK: - macOS Lyrics

    @ViewBuilder
    private var macOSLyricsForm: some View {
        Section {
            Toggle("在顶部菜单栏显示实时单行歌词", isOn: $appState.menuBarLyricsEnabled)
            Toggle("启用悬浮桌面歌词窗口", isOn: $appState.desktopLyricsEnabled)

            if appState.desktopLyricsEnabled {
                Toggle("锁定桌面歌词（鼠标穿透）", isOn: $appState.desktopLyricsLocked)

                LabeledContent("字号") {
                    HStack(spacing: 10) {
                        Slider(value: $appState.desktopLyricsFontSize, in: 16...44, step: 1)
                            .frame(width: 160)
                        Text("\(Int(appState.desktopLyricsFontSize))pt")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                LabeledContent("透明度") {
                    HStack(spacing: 10) {
                        Slider(value: $appState.desktopLyricsOpacity, in: 0.35...1.0)
                            .frame(width: 160)
                        Text("\(Int(appState.desktopLyricsOpacity * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                LabeledContent("颜色") {
                    Picker("颜色", selection: $appState.desktopLyricsColorHex) {
                        Text("纯白").tag("#FFFFFF")
                        Text("鲸蓝").tag("#3B9EFF")
                        Text("冰蓝").tag("#7DD3FC")
                        Text("琥珀").tag("#FCD34D")
                        Text("薄荷").tag("#6EE7B7")
                    }
                    .labelsHidden()
                }
            }
        } header: {
            Text("macOS 菜单栏与桌面歌词")
        }
    }

    // MARK: - LAN P2P Sync

    @ViewBuilder
    private var lanSyncForm: some View {
        Section {
            LabeledContent("同步服务") {
                if appState.lanHostInfo == nil {
                    Button("开启局域网同步服务") {
                        Task { await appState.startLanSyncHost() }
                    }
                    .buttonStyle(.whaleLoading(.secondary, isLoading: appState.isSyncingLan))
                    .disabled(appState.isSyncingLan)
                } else {
                    Button("停止同步服务", role: .destructive) {
                        Task { await appState.stopLanSyncHost() }
                    }
                    .buttonStyle(.whaleDestructive)
                    .disabled(appState.isSyncingLan)
                }
            }

            if let host = appState.lanHostInfo {
                hostInfoRow(host)
            }

            LabeledContent("连接对端") {
                HStack(spacing: 8) {
                    TextField("粘贴完整配对信息或二维码内容…", text: $peerPairingInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180, maxWidth: 300)
                    // The single primary action of this tab: connect to a peer.
                    Button("连接同步") {
                        let payload = peerPairingInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await appState.syncWithLanPeer(payload: payload) }
                    }
                    .buttonStyle(.whaleLoading(.primary, isLoading: appState.isSyncingLan))
                    .disabled(
                        peerPairingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || appState.isSyncingLan
                    )
                }
            }

            if let status = appState.lanSyncStatus {
                LabeledContent("最近结果") {
                    Text(status)
                        .font(WhaleTypography.rowFootnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text("局域网直连同步")
        } footer: {
            Text("在同一 Wi-Fi 下与其他设备互传歌单、收藏与设置")
        }
    }

    private func hostInfoRow(_ host: FfiLanSyncHostInfo) -> some View {
        HStack(spacing: 20) {
            if let qrImage = generateQRCode(from: host.qrPayload) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 132, height: 132)
                    .padding(8)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
            }

            VStack(alignment: .leading, spacing: 6) {
                // 配对需要地址和会话令牌，引导用户复制完整链接。
                Text("请在另一台设备扫码或粘贴完整配对信息")
                    .font(WhaleTypography.rowFootnote)
                    .foregroundStyle(.secondary)
                Text("地址：\(host.hostIp):\(host.port)")
                    .font(.caption.monospaced())
                Text("有效期至：\(WhaleFormat.timestamp(host.expiresAtMs))")
                    .font(WhaleTypography.rowFootnote)
                    .foregroundStyle(.secondary)

                Button("复制完整配对信息") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(host.qrPayload, forType: .string)
                    appState.showToast("已复制配对信息")
                }
                .buttonStyle(.whaleSecondary(compact: true))
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Backup

    @ViewBuilder
    private var backupForm: some View {
        Section {
            LabeledContent("备份范围") {
                Text("本地歌单与收藏记录")
                    .foregroundStyle(.secondary)
            }

            LabeledContent("导入与导出") {
                HStack(spacing: 8) {
                    Button("导出备份") {
                        isExportingBackup = true
                        backupPassphrase = ""
                        showBackupPassphraseSheet = true
                    }
                    .buttonStyle(.whaleSecondary)

                    Button("导入备份") {
                        isExportingBackup = false
                        backupPassphrase = ""
                        showBackupPassphraseSheet = true
                    }
                    .buttonStyle(.whaleSecondary)
                }
            }

            if let status = appState.backupStatus {
                LabeledContent("最近结果") {
                    Text(status)
                        .font(WhaleTypography.rowFootnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text("离线备份")
        } footer: {
            Text("备份仅含本地歌单与收藏记录。导入时合并数据，保留较新的编辑和删除记录。")
        }
    }

    private var backupPassphraseModal: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isExportingBackup ? "导出备份" : "导入备份")
                .font(.headline)
            Text(isExportingBackup
                 ? "设置口令可加密歌单与收藏记录，留空则导出明文备份。音频文件需另行保存。"
                 : "加密备份请填写导出时的口令。导入时会跳过已有或已被较新记录删除的项目。")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("可选加密口令", text: $backupPassphrase)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showBackupPassphraseSheet = false }
                    .buttonStyle(.whaleSecondary)
                Button(isExportingBackup ? "选择保存位置…" : "选择备份文件…") {
                    let pass = backupPassphrase
                    showBackupPassphraseSheet = false
                    if isExportingBackup {
                        if let url = BookmarkManager.shared.pickBackupSavePath() {
                            appState.exportBackup(to: url.path, passphrase: pass)
                        }
                    } else if let url = BookmarkManager.shared.pickBackupFile() {
                        appState.importBackup(from: url.path, passphrase: pass)
                    }
                }
                .buttonStyle(.whalePrimary)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    // MARK: - Appearance

    @ViewBuilder
    private var appearanceForm: some View {
        Section {
            LabeledContent("色彩模式") {
                WhaleSegmentedControl(
                    segments: ThemeMode.allCases.map { WhaleSegment($0.title, symbolName: $0.symbolName) },
                    selection: $appState.themeMode,
                    value: { segment in
                        ThemeMode.allCases.first { $0.title == segment.id } ?? .system
                    },
                    accessibilityLabel: "色彩模式"
                )
            }
        } header: {
            Text("外观")
        } footer: {
            Text("「跟随系统」会随 macOS 外观自动切换；选择浅色或深色后固定为该外观")
        }
    }

    // MARK: - About

    @ViewBuilder
    private var aboutForm: some View {
        Section {
            HStack(spacing: 14) {
                WhaleAppIconView(size: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text("WhaleMusic")
                        .font(.title3.bold())
                        .tracking(-0.3)
                    Text(appState.engineVersion.isEmpty ? "WhaleMusic" : "版本 v\(appState.engineVersion)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 6)
        } header: {
            Text("应用信息")
        }

        Section {
            Text("聚合主流音乐平台曲库，播放时自动切换可用音源。")
                .font(.callout)
                .foregroundStyle(.secondary)
        } header: {
            Text("应用简介")
        }
    }

    private func generateQRCode(from payload: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
