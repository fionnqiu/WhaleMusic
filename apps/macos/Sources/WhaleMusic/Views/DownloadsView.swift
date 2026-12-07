import AppKit
import SwiftUI
import WhaleCoreBindings

/// Displays active and completed download tasks with HTTP Range progress, live speed,
/// pause/resume/cancel controls, Finder reveal, and expandable error diagnostics.
/// Displays active and completed download tasks with HTTP Range progress, live speed,
/// pause/resume/cancel controls, Finder reveal, and expandable error diagnostics.
/// Supports both compact toolbar popover presentation and full window presentation.
struct DownloadsView: View {
    @Bindable var appState: AppState
    var isCompactPopover: Bool = false
    @State private var expandedErrorTaskId: String?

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
                    .buttonStyle(.borderless)
                    .help("刷新队列")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: isCompactPopover ? 12 : 18) {
                    summaryStrip

                    if appState.downloads.isEmpty {
                        ContentUnavailableView(
                            "暂无下载任务",
                            systemImage: "arrow.down.circle",
                            description: Text("在发现、搜索或歌单中点击下载，支持断点续传、魔数校验与自动写入封面歌词标签。")
                        )
                        .padding(isCompactPopover ? 22 : 36)
                        .frame(maxWidth: .infinity)
                        .whaleGlassCard()
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(appState.downloads) { task in
                                downloadRow(task)
                            }
                        }
                    }
                }
                .padding(isCompactPopover ? 16 : 24)
                .padding(.bottom, isCompactPopover ? 12 : 86)
            }
        }
    }

    private var summaryStrip: some View {
        let activeCount = appState.downloads.filter { $0.state == .downloading || $0.state == .pending }.count
        let completedCount = appState.downloads.filter { $0.state == .completed }.count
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
        let speed = appState.downloadSpeeds[task.id] ?? 0
        let progress: Double = {
            guard let total = task.totalBytes, total > 0 else { return 0 }
            return min(1.0, Double(task.receivedBytes) / Double(total))
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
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

                        Text(task.state.displayName)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(task.state.badgeColor.opacity(0.16), in: Capsule())
                            .foregroundStyle(task.state.badgeColor)
                    }

                    Text(task.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    if task.state == .downloading {
                        Text(WhaleFormat.speed(speed))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let total = task.totalBytes, total > 0 {
                        Text("\(WhaleFormat.bytes(task.receivedBytes)) / \(WhaleFormat.bytes(total))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if task.receivedBytes > 0 {
                        Text(WhaleFormat.bytes(task.receivedBytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    switch task.state {
                    case .downloading, .pending:
                        Button(action: { appState.pauseDownload(taskId: task.id) }) {
                            Image(systemName: "pause.circle")
                        }
                        .buttonStyle(.plain)
                        .help("暂停")

                        Button(action: { appState.cancelDownload(taskId: task.id) }) {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .help("取消")

                    case .paused, .failed:
                        Button(action: { appState.resumeDownload(taskId: task.id) }) {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.plain)
                        .help("继续 / 重试")

                        Button(action: { appState.cancelDownload(taskId: task.id) }) {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .help("取消")

                    case .completed:
                        if let finalPath = task.finalPath {
                            Button(action: {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: finalPath)])
                            }) {
                                Label("在 Finder 中显示", systemImage: "folder")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                    case .cancelled:
                        EmptyView()
                    }
                }
            }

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
                    .buttonStyle(.plain)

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
    }
}
