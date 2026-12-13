import AppKit
import SwiftUI
import WhaleCoreBindings

/// Active and completed download tasks with HTTP Range progress, live speed,
/// pause/resume/cancel/retry/delete controls, Finder reveal, and expandable error diagnostics.
/// Supports both the compact toolbar popover and a full-window presentation.
struct DownloadsView: View {
    @Bindable var appState: AppState
    var isCompactPopover: Bool = false
    @State private var expandedErrorTaskId: String?
    @State private var selection = TrackSelectionModel()
    @State private var pendingDeletion: [FfiDownloadTask] = []
    @State private var showDeleteConfirm = false
    @State private var applying = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            if isCompactPopover {
                HStack(spacing: 10) {
                    Label("已下载与下载队列", systemImage: "arrow.down.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button(action: { appState.refreshDownloads() }) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.whaleTool)
                    .help("刷新队列")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider()
            }

            if !appState.downloads.isEmpty {
                downloadActions
            }
            ScrollView {
                VStack(alignment: .leading, spacing: isCompactPopover ? 12 : 18) {
                    summaryStrip

                    if appState.downloads.isEmpty {
                        ContentUnavailableView(
                            "暂无下载任务",
                            systemImage: "arrow.down.circle",
                            description: Text("在任意歌曲或歌单点击下载后，将在此展示封面、时长与下载进度")
                        )
                        .padding(isCompactPopover ? 22 : 36)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                    } else {
                        LazyVStack(spacing: 10) {
                            // 弹窗与完整视图都按需创建行，后面的任务同样可操作。
                            ForEach(appState.downloads) { task in
                                downloadRow(task)
                            }
                        }
                    }
                }
                .padding(isCompactPopover ? 16 : 24)
                .padding(.bottom, isCompactPopover ? 12 : 96)
            }
        }
        .onAppear { appState.refreshDownloads() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { appState.refreshDownloads() }
        }
        .onChange(of: appState.downloads.map(\.id)) { _, ids in
            selection.selectedUids.formIntersection(ids)
            if ids.isEmpty { selection.exit() }
        }
        .alert("删除下载", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("仅移除记录") { apply(.remove, to: pendingDeletion) }
            Button("删除记录与文件", role: .destructive) { apply(.delete, to: pendingDeletion) }
        } message: {
            let name = pendingDeletion.count == 1 ? "「\(pendingDeletion[0].title)」" : "\(pendingDeletion.count) 项下载"
            Text("将移除\(name)，停止相关任务并清理临时文件。选择删除文件还会删除已下载的音频及同名歌词。")
        }
    }

    private var downloadActions: some View {
        let chosen = appState.downloads.filter { selection.isSelected($0.id) }
        return HStack {
            Button(selection.isActive ? "完成" : "多选") {
                if selection.isActive { selection.exit() } else { selection.enter() }
            }
            if selection.isActive {
                Button(chosen.count == appState.downloads.count ? "取消全选" : "全选") {
                    selection.toggleSelectAll(appState.downloads.map(\.id))
                }
                Text("已选 \(chosen.count) 项")
                Spacer()
                Menu("批量操作") {
                    ForEach([AppState.DownloadAction.pause, .resume, .cancel], id: \.rawValue) { action in
                        let eligible = chosen.filter(action.accepts)
                        Button("\(action.rawValue)（\(eligible.count)）") { apply(action, to: eligible) }
                            .disabled(eligible.isEmpty)
                    }
                    Divider()
                    Button("删除下载…", role: .destructive) { requestDeletion(chosen) }
                }
                .fixedSize()
                .disabled(chosen.isEmpty)
            } else {
                Spacer()
                Button(BookmarkManager.shared.needsDownloadAuthorization ? "重新授权下载目录" : "授权已有目录") {
                    // 恢复历史目录访问权，当前新任务的保存位置由设置页管理。
                    if BookmarkManager.shared.pickDirectory(
                        title: "选择已有下载所在的目录", prompt: "授权", persistAsDownloadDir: true
                    ) != nil { appState.refreshDownloads() }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .disabled(applying)
    }

    private var summaryStrip: some View {
        let activeCount = appState.downloads.filter { $0.state.isActive }.count
        let completedCount = appState.completedDownloadCount
        let failedCount = appState.downloads.filter { $0.state == .failed }.count

        return HStack(spacing: 12) {
            statCard(title: "进行中", value: "\(activeCount)", color: .accentColor)
            statCard(title: "已完成", value: "\(completedCount)", color: .green)
            statCard(title: "失败", value: "\(failedCount)", color: .red)
            Spacer()
            Text("保存目录：\(appState.settings.downloadDir)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(14)
        .whaleGlassCard()
    }

    private func statCard(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(color)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func downloadRow(_ task: FfiDownloadTask) -> some View {
        let unavailable = task.state == .completed && !task.isPlayable
        let speed = appState.downloadSpeeds[task.id] ?? 0
        let progress: Double = {
            guard let total = task.totalBytes, total > 0 else { return 0 }
            return min(1.0, Double(task.receivedBytes) / Double(total))
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if selection.isActive {
                    Toggle("选择\(task.title)", isOn: Binding(
                        get: { selection.isSelected(task.id) },
                        set: { selected in
                            if selected != selection.isSelected(task.id) { selection.toggle(task.id) }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                }
                TrackArtworkView(urlString: task.artworkUrl, size: 40, cornerRadius: WhaleRadius.artworkSmall)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(task.title)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)

                        Text(task.quality.shortLabel)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())

                        Text(unavailable ? "文件不可用" : task.state.displayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((unavailable ? Color.orange : task.state.badgeColor).opacity(0.16), in: Capsule())
                            .foregroundStyle(unavailable ? Color.orange : task.state.badgeColor)
                    }

                    Text(task.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if !selection.isActive {
                    switch task.state {
                    case .downloading, .pending:
                        Button(action: { apply(.pause, to: [task]) }) {
                            Image(systemName: "pause.circle")
                        }
                        .buttonStyle(.whaleTool)
                        .help("暂停下载")

                        Button(action: { apply(.cancel, to: [task]) }) {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.whaleTool)
                        .help("取消下载")

                    case .paused:
                        Button(action: { apply(.resume, to: [task]) }) {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.whaleTool)
                        .help("继续下载")

                        Button(action: { apply(.cancel, to: [task]) }) {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.whaleTool)
                        .help("取消下载")

                    case .completed where !unavailable:
                        Button(action: { appState.playDownloadedTask(task) }) {
                            Image(systemName: "play.circle.fill")
                        }
                        .buttonStyle(.whaleTool)
                        .help("立即播放")

                    case .failed, .cancelled, .completed:
                        Button(action: { apply(.resume, to: [task]) }) {
                            Image(systemName: "arrow.clockwise.circle")
                        }
                        .buttonStyle(.whaleTool)
                        .help("重试")

                    }

                    Menu {
                        if task.isPlayable {
                            Button("立即播放") { appState.playDownloadedTask(task) }
                            let actionTrack = appState.resolveDownloadActionTrack(task)
                            Button(appState.favoriteIds.contains(actionTrack.uid) ? "取消收藏" : "添加到「收藏」") {
                                appState.toggleFavorite(actionTrack)
                            }
                            Button("添加到播放列表") {
                                let added = appState.addTracksToQueue([actionTrack])
                                appState.showToast(added > 0 ? "已添加到播放列表：\(actionTrack.title)" : "该歌曲已在播放列表中")
                            }
                            if !appState.customPlaylists.isEmpty {
                                Menu("添加到歌单") {
                                    ForEach(appState.customPlaylists) { playlist in
                                        Button(playlist.name) { appState.addTracks([actionTrack], toPlaylist: playlist) }
                                    }
                                }
                            }
                            Divider()
                            if let finalPath = task.finalPath {
                                Button("在 Finder 中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: finalPath)])
                                }
                            }
                        } else if task.state == .failed || task.state == .cancelled || unavailable {
                            Button("重新下载") { apply(.resume, to: [task]) }
                        }
                        Button("删除下载…", role: .destructive) {
                            requestDeletion([task])
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 24, height: 24)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            .disabled(applying)

            HStack {
                if task.state == .downloading { Text(WhaleFormat.speed(speed)) }
                if let total = task.totalBytes, total > 0 {
                    Text("\(WhaleFormat.bytes(task.receivedBytes)) / \(WhaleFormat.bytes(total))")
                } else if task.receivedBytes > 0 {
                    Text(WhaleFormat.bytes(task.receivedBytes))
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            if task.state == .downloading || task.state == .paused {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
            }

            if let errorMsg = task.errorMsg, !errorMsg.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button(action: {
                        expandedErrorTaskId = expandedErrorTaskId == task.id ? nil : task.id
                    }) {
                        Label(
                            expandedErrorTaskId == task.id ? "隐藏错误详情" : "查看错误详情",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.red)
                    }
                    .buttonStyle(.whaleContent)

                    if expandedErrorTaskId == task.id {
                        Text(errorMsg)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(14)
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !selection.isActive && task.isPlayable {
                appState.playDownloadedTask(task)
            }
        }
    }

    private func requestDeletion(_ tasks: [FfiDownloadTask]) {
        pendingDeletion = tasks
        showDeleteConfirm = true
    }

    private func apply(_ action: AppState.DownloadAction, to tasks: [FfiDownloadTask]) {
        guard !applying, !tasks.isEmpty else { return }
        applying = true
        Task {
            let failed = await appState.applyDownloadAction(action, to: tasks)
            selection.selectedUids.subtract(tasks.map(\.id).filter { !failed.contains($0) })
            if selection.selectedUids.isEmpty { selection.exit() }
            applying = false
        }
    }
}
