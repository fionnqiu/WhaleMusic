import SwiftUI
import WhaleCoreBindings

/// macOS 原生三平台独立音源动态评分视图：
/// - 展示网易云音乐 / QQ 音乐 / 酷狗音乐 3 个平台手风琴卡片（默认全部收起）；
/// - 任意时刻仅展开 1 个平台的二级列表，点击其他平台时已展开项平滑收回；
/// - 二级列表严格按当前平台综合总分降序展示支持的全部 LX 音源及五维度指标明细；
/// - 顶部导航与操作栏由 `PluginsView` 统一承载，和鸿蒙端保持完全一致的层级与文案。
struct SourceScoresView: View {
    @Bindable var appState: AppState
    @Binding var showResetConfirm: Bool
    @State private var expandedPlatformId: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("按平台独立统计延迟、错误率、内容命中率、时长准确度与重试率（满分 100 分），播放解析自动按总分由高到低选取音源。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)

                if appState.isLoadingSourceScores && appState.platformSourceScores.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在加载各平台音源评分…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(28)
                    .whaleGlassCard()
                } else if appState.platformSourceScores.isEmpty {
                    ContentUnavailableView(
                        "暂无平台评分数据",
                        systemImage: "waveform.circle",
                        description: Text("请先在音源列表中启用至少一个落雪自定义音源。")
                    )
                    .padding(28)
                    .frame(maxWidth: .infinity)
                    .whaleGlassCard()
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(appState.platformSourceScores) { group in
                            platformAccordionCard(group)
                        }
                    }
                }
            }
            .padding(24)
            .padding(.bottom, 86)
        }
        .onAppear {
            appState.refreshSourceScores()
        }
        .alert("重置音源评分", isPresented: $showResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) {
                appState.resetSourceScores()
            }
        } message: {
            Text("确定将全部 3 个平台的音源评分恢复为默认基准分吗？")
        }
    }

    private func platformAccordionCard(_ group: FfiPlatformSourceScores) -> some View {
        let isExpanded = expandedPlatformId == group.platformId
        return VStack(spacing: 0) {
            Button {
                // 手风琴互斥展开：切到新平台时自动平滑收起前一个平台
                withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springTransition)) {
                    expandedPlatformId = isExpanded ? nil : group.platformId
                }
            } label: {
                HStack(spacing: 12) {
                    PlatformBadgeView(platformId: group.platformId, size: 36)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.platformName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(platformSummary(group))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                    .padding(.horizontal, 14)

                if group.sources.isEmpty {
                    Text("当前没有支持该平台的 LX 音源")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(group.sources.enumerated()), id: \.element.id) { idx, item in
                            sourceScoreRow(item, rank: idx + 1)
                            if idx < group.sources.count - 1 {
                                Divider()
                                    .padding(.leading, 46)
                                    .padding(.trailing, 14)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .whaleGlassCard(cornerRadius: WhaleRadius.innerControl)
    }

    private func sourceScoreRow(_ item: FfiSourceScoreItem, rank: Int) -> some View {
        let tint = scoreTint(item.totalScore)
        let ratio = max(0.04, min(1.0, item.totalScore / 100.0))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("#\(rank)")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(rank == 1 ? WhaleTheme.accentColor : .secondary)
                    .frame(width: 26, alignment: .leading)

                Text(item.sourceName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(item.enabled ? .primary : .secondary)
                    .lineLimit(1)

                if item.inCooldown {
                    Text("冷却中")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.14), in: Capsule())
                        .foregroundStyle(.red)
                } else if !item.enabled {
                    Text("未启用")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                Text(String(format: "%.1f 分", item.totalScore))
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .foregroundStyle(tint)
            }

            // 综合分可视化进度条（0 ~ 100 分）
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(6, geo.size.width * ratio))
                }
            }
            .frame(height: 5)
            .padding(.leading, 36)

            HStack(spacing: 12) {
                if item.totalRequests == 0 {
                    Text("默认基准分 · 暂未产生请求记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(
                        "延迟 \(item.avgLatencyMs)ms · 错 \(Int((item.errorRate * 100).rounded()))% · 命 \(Int((item.hitRate * 100).rounded()))% · 准 \(Int((item.accuracyRate * 100).rounded()))% · 重 \(Int((item.retryRate * 100).rounded()))%"
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Text(
                        "请求 \(item.totalRequests) 次 · 错 \(Int(item.errorScore.rounded())) / 命 \(Int(item.hitScore.rounded())) / 准 \(Int(item.accuracyScore.rounded())) / 延 \(Int(item.latencyScore.rounded())) / 重 \(Int(item.retryScore.rounded()))"
                    )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, 36)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .opacity(item.enabled ? 1.0 : 0.72)
    }

    private func platformSummary(_ group: FfiPlatformSourceScores) -> String {
        guard let top = group.sources.first else {
            return "暂无支持该平台的 LX 音源"
        }
        let enabledCount = group.sources.filter(\.enabled).count
        return String(
            format: "共 %d 个音源（已启用 %d） · 最高 %.1f 分",
            group.sources.count,
            enabledCount,
            top.totalScore
        )
    }

    private func scoreTint(_ score: Double) -> Color {
        if score >= 80 {
            return .green
        }
        if score >= 60 {
            return .orange
        }
        return .red
    }
}
