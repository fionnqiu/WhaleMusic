import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import WhaleCoreBindings

/// Unified application preferences integrating Audio Source / Plugin Hub alongside playback quality &
/// smart fallback, download directory & bookmarks, stream cache, macOS lyrics, LAN P2P sync, and backup.
struct SettingsView: View {
    @Bindable var appState: AppState

    @State private var peerPairingInput = ""
    @State private var showBackupPassphraseSheet = false
    @State private var isExportingBackup = true
    @State private var backupPassphrase = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                WhaleBrandLockup(compact: false)

                Spacer()

                Picker("设置分区", selection: $appState.selectedSettingsTab) {
                    ForEach(SettingsTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            Group {
                switch appState.selectedSettingsTab {
                case .plugins:
                    PluginsView(appState: appState, embeddedInSettings: true)
                case .playback:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            playbackAndQualitySection
                        }
                        .padding(24)
                        .padding(.bottom, 86)
                    }
                case .storageLyrics:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            downloadAndCacheSection
                            macOSLyricsSection
                        }
                        .padding(24)
                        .padding(.bottom, 86)
                    }
                case .syncBackup:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            lanSyncSection
                            backupSection
                        }
                        .padding(24)
                        .padding(.bottom, 86)
                    }
                }
            }
            .animation(reduceMotion ? nil : WhaleTheme.springTransition, value: appState.selectedSettingsTab)
        }
        .sheet(isPresented: $showBackupPassphraseSheet) {
            backupPassphraseModal
        }
    }

    // MARK: - Playback & Smart Fallback
    private var playbackAndQualitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("播流与智能换源")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("在线试听默认音质")
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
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
                    .frame(width: 240)
                }

                GridRow {
                    Text("跨源替补策略")
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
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
                    .frame(width: 340)
                }

                GridRow {
                    Text("本地优先")
                        .foregroundStyle(.secondary)
                    Toggle("已下载或本地曲库匹配时优先播本地文件", isOn: Binding(
                        get: { appState.settings.preferLocalPlayback },
                        set: {
                            appState.settings.preferLocalPlayback = $0
                            appState.saveSettings()
                        }
                    ))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .whaleGlassCard()
    }

    // MARK: - Download & Cache
    private var downloadAndCacheSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("下载与在线缓存")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("默认下载音质")
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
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
                    .frame(width: 240)
                }

                GridRow {
                    Text("下载保存目录")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(appState.settings.downloadDir)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("更改目录…") {
                            if let url = BookmarkManager.shared.pickDirectory(
                                title: "选择下载保存目录",
                                prompt: "授权",
                                persistAsDownloadDir: true
                            ) {
                                appState.settings.downloadDir = url.path
                                appState.saveSettings()
                            }
                        }
                        .controlSize(.small)
                    }
                }

                GridRow {
                    Text("文件命名模板")
                        .foregroundStyle(.secondary)
                    TextField("{artist} - {title}.{ext}", text: Binding(
                        get: { appState.settings.filenameTemplate },
                        set: {
                            appState.settings.filenameTemplate = $0
                            appState.saveSettings()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                }

                GridRow {
                    Text("并发下载数")
                        .foregroundStyle(.secondary)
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
                    .frame(width: 160, alignment: .leading)
                }

                GridRow {
                    Text("旁路 .lrc 文件")
                        .foregroundStyle(.secondary)
                    Toggle("下载完成后同步保存同名 .lrc 歌词文件", isOn: Binding(
                        get: { appState.settings.writeSiblingLrc },
                        set: {
                            appState.settings.writeSiblingLrc = $0
                            appState.saveSettings()
                        }
                    ))
                }

                GridRow {
                    Text("在线试听缓存")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Text("当前已用 \(WhaleFormat.bytes(appState.streamCacheBytes)) / 上限 \(WhaleFormat.bytes(appState.settings.streamCacheMaxBytes))")
                            .font(.caption.monospacedDigit())
                        Button("清空缓存") {
                            appState.clearStreamCache()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .whaleGlassCard()
    }

    // MARK: - macOS Lyrics
    private var macOSLyricsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("macOS 菜单栏与桌面歌词")
                .font(.headline)

            Toggle("在顶部菜单栏显示实时单行歌词", isOn: $appState.menuBarLyricsEnabled)
            Toggle("启用悬浮桌面歌词窗口", isOn: $appState.desktopLyricsEnabled)

            if appState.desktopLyricsEnabled {
                Toggle("锁定桌面歌词（鼠标穿透）", isOn: $appState.desktopLyricsLocked)

                HStack(spacing: 18) {
                    HStack {
                        Text("字号 \(Int(appState.desktopLyricsFontSize))pt")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $appState.desktopLyricsFontSize, in: 16...44, step: 1)
                            .frame(width: 140)
                    }

                    HStack {
                        Text("透明度 \(Int(appState.desktopLyricsOpacity * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(value: $appState.desktopLyricsOpacity, in: 0.35...1.0)
                            .frame(width: 140)
                    }

                    Picker("颜色", selection: $appState.desktopLyricsColorHex) {
                        Text("纯白").tag("#FFFFFF")
                        Text("鲸蓝").tag("#3B9EFF")
                        Text("冰蓝").tag("#7DD3FC")
                        Text("琥珀").tag("#FCD34D")
                        Text("薄荷").tag("#6EE7B7")
                    }
                    .frame(width: 140)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .whaleGlassCard()
    }

    // MARK: - LAN P2P Sync
    private var lanSyncSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("局域网直连同步 (LAN P2P · 零云端)")
                        .font(.headline)
                    Text("同 Wi-Fi 下通过临时 AES-256-GCM 加密通道双向合并音源、订阅、歌单、收藏与设置。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if appState.lanHostInfo == nil {
                    Button("开启局域网同步主机") {
                        Task { await appState.startLanSyncHost() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(appState.isSyncingLan)
                } else {
                    Button("关闭主机", role: .destructive) {
                        Task { await appState.stopLanSyncHost() }
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let host = appState.lanHostInfo {
                HStack(spacing: 20) {
                    if let qrImage = generateQRCode(from: host.qrPayload) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 144, height: 144)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("6 位数字配对码")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(host.pairingPin)
                            .font(.system(size: 28, weight: .bold, design: .monospaced))
                            .foregroundStyle(WhaleTheme.accentColor)
                            .textSelection(.enabled)
                        Text("地址：\(host.hostIp):\(host.port)")
                            .font(.caption.monospaced())
                        Text("有效期至：\(WhaleFormat.timestamp(host.expiresAtMs))")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button("复制完整配对 Payload") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(host.qrPayload, forType: .string)
                            appState.showToast("已复制配对信息")
                        }
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: WhaleRadius.innerControl))
            }

            Divider()

            HStack(spacing: 10) {
                TextField("作为对端连接：粘贴主机二维码 Payload JSON", text: $peerPairingInput)
                    .textFieldStyle(.roundedBorder)
                Button("立即双向同步") {
                    let payload = peerPairingInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { await appState.syncWithLanPeer(payload: payload) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(peerPairingInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appState.isSyncingLan)
            }

            if let status = appState.lanSyncStatus {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .whaleGlassCard()
    }

    // MARK: - Backup
    private var backupSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("离线加密备份 (.whalebkp)")
                .font(.headline)

            HStack(spacing: 12) {
                Button("导出备份包…") {
                    isExportingBackup = true
                    backupPassphrase = ""
                    showBackupPassphraseSheet = true
                }
                .buttonStyle(.borderedProminent)

                Button("导入恢复备份…") {
                    isExportingBackup = false
                    backupPassphrase = ""
                    showBackupPassphraseSheet = true
                }
                .buttonStyle(.bordered)

                if let status = appState.backupStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .whaleGlassCard()
    }

    private var backupPassphraseModal: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isExportingBackup ? "导出 .whalebkp 备份" : "导入 .whalebkp 备份")
                .font(.headline)
            Text("可选口令（设置后将使用 Argon2id + AES-256-GCM 加密保护插件敏感变量；留空则导出明文 ZIP）")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("加密口令（可留空）", text: $backupPassphrase)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showBackupPassphraseSheet = false }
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
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 420)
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
