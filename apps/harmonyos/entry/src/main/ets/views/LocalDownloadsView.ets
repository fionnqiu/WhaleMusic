import {
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import {
  DownloadTask,
  LocalTrack,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';
import { G2Artwork, G2Card, G2ClipBox } from '../components/G2Container';
import { EmptyStateView } from '../components/EmptyStateView';

export interface LocalDownloadsParam {
  initialTab?: number; // 0: 本地音频, 1: 下载列表
  title?: string;
  dedicated?: boolean;
}

/**
 * 「本地」/「下载」独立二级页面（支持从「我的」单行四入口分别直达）：
 * - 当 `dedicated` 为 true 时隐藏多余 Tab 切换，直接呈现对应独立页面内容；
 * - 本地音频与下载任务列表均收纳在 `G2Card` 中，行高 >= 64vp，按钮热区统一升级满足触控规范。
 */
@Component
export struct LocalDownloadsView {
  @Prop initialTab: number = 0;
  @Prop dedicated: boolean = false;

  @StorageProp('wm_localTracks') localTracks: LocalTrack[] = [];
  @StorageProp('wm_downloads') downloads: DownloadTask[] = [];
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;

  @StorageLink('wm_localDownloadsTab') activeTab: number = 0;
  @StorageProp('wm_localImportTrigger') @Watch('onImportTriggerChanged') importTrigger: number = 0;
  @State @Watch('onTabIndexesChanged') tabIndexes: number[] = [0];
  @State private scanning: boolean = false;
  private lastImportTrigger: number = 0;

  @State private topSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '本地音频' },
      { text: '下载列表' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: WhaleTheme.TEXT_SECONDARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: WhaleTheme.SURFACE_CARD,
    selectedBackgroundColor: WhaleTheme.ACCENT_PRIMARY
  });

  aboutToAppear(): void {
    this.activeTab = this.initialTab === 1 ? 1 : 0;
    this.tabIndexes = [this.activeTab];
    this.lastImportTrigger = this.importTrigger;
  }

  onImportTriggerChanged(): void {
    if (this.importTrigger !== this.lastImportTrigger) {
      this.lastImportTrigger = this.importTrigger;
      this.handlePickDocumentAudio();
    }
  }

  onTabIndexesChanged(): void {
    if (this.tabIndexes.length > 0 && this.tabIndexes[0] !== this.activeTab) {
      const next = this.tabIndexes[0];
      this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
        this.activeTab = next;
      });
    }
  }

  private async handlePickDocumentAudio(): Promise<void> {
    if (this.scanning) {
      return;
    }
    const ctx = AppStorage.get<common.UIAbilityContext>('abilityContext');
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    this.scanning = true;
    try {
      const stagedDir = await HarmonyFilePicker.pickDocumentAudioAndStage(ctx, filesDir);
      if (stagedDir === null) {
        return;
      }
      const scanned = await WhaleCoreBridge.scanLocalDirectory(stagedDir);
      await WhaleStore.get().refreshLocalTracks();
      WhaleStore.get().showSuccess(`已从文件管理导入并入库 ${scanned.length} 首`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.scanning = false;
    }
  }

  private progressPercent(task: DownloadTask): number {
    if (task.state === 'completed') {
      return 100;
    }
    const total = task.total_bytes ?? 0;
    if (total <= 0) {
      return 0;
    }
    return Math.min(100, Math.round((task.received_bytes / total) * 100));
  }

  private stateLabel(state: string): string {
    switch (state) {
      case 'pending':
        return '等待中';
      case 'downloading':
        return '下载中';
      case 'paused':
        return '已暂停';
      case 'completed':
        return '已下载';
      case 'failed':
        return '下载失败';
      case 'cancelled':
        return '已取消';
      default:
        return state;
    }
  }

  private stateColor(state: string): ResourceColor {
    switch (state) {
      case 'completed':
        return WhaleTheme.ACCENT_EMERALD;
      case 'downloading':
        return WhaleTheme.ACCENT_PRIMARY;
      case 'paused':
        return WhaleTheme.BADGE_WARN_TEXT;
      case 'failed':
      case 'cancelled':
        return WhaleTheme.ACCENT_ROSE;
      default:
        return WhaleTheme.TEXT_SECONDARY;
    }
  }

  private downloadSubtitle(task: DownloadTask): string {
    const parts: string[] = [task.artist];
    if (task.album && task.album.trim().length > 0) {
      parts.push(task.album.trim());
    }
    parts.push(WhaleTheme.qualityShortBadge(task.quality));
    if (task.state !== 'completed') {
      parts.push(this.stateLabel(task.state));
    }
    return parts.join(' · ');
  }

  private playDownloadedTask(task: DownloadTask): void {
    if (!task.final_path || task.final_path.length === 0) {
      WhaleStore.get().showToast('该歌曲尚未下载完成');
      return;
    }
    const track: Track = {
      uid: `download:${task.id}`,
      plugin_id: 'local',
      raw_id: task.final_path,
      title: task.title,
      artist: task.artist,
      album: task.album,
      duration_sec: task.duration_sec,
      artwork_url: task.artwork_url,
      extra_json: '{}'
    };
    const playableAll = this.downloads
      .filter((d: DownloadTask) => d.state === 'completed' && (d.final_path ?? '').length > 0)
      .map((d: DownloadTask): Track => {
        return {
          uid: `download:${d.id}`,
          plugin_id: 'local',
          raw_id: d.final_path as string,
          title: d.title,
          artist: d.artist,
          album: d.album,
          duration_sec: d.duration_sec,
          artwork_url: d.artwork_url,
          extra_json: '{}'
        };
      });
    WhaleStore.get().playTrack(track, playableAll.length > 0 ? playableAll : [track]);
  }

  build() {
    Column({ space: WhaleTheme.GAP_CARD }) {
      // 独立「本地」/「下载」模式隐藏顶部 SegmentButton，仅在聚合路由时展示切换
      if (!this.dedicated) {
        Column() {
          SegmentButton({
            options: this.topSegmentOptions,
            selectedIndexes: $tabIndexes,
            enableStateAnimation: true
          })
        }
        .width('100%')
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint),
          top: WhaleTheme.contentTopInset(this.topSafeVp)
        })
      }

      if (this.activeTab === 0) {
        List({ space: WhaleTheme.GAP_CARD }) {
          if (this.dedicated) {
            ListItem() {
              Column().height(Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 4)
            }
          }
          if (this.localTracks.length === 0) {
            ListItem() {
              G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                EmptyStateView({
                  icon: $r('sys.symbol.folder_fill'),
                  title: '暂无本地音频',
                  subtitle: '点击右上角「+」按钮从文件管理导入本地歌曲',
                  actionTitle: '导入本地音频',
                  onAction: () => {
                    this.handlePickDocumentAudio();
                  }
                })
              }
            }
          } else {
            ListItem() {
              G2Card({
                radius: WhaleTheme.RADIUS_MD,
                cardPadding: { left: 4, right: 4, top: 6, bottom: 6 }
              }) {
                Column() {
                  ForEach(this.localTracks, (local: LocalTrack, idx: number) => {
                    Column() {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
                        Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
                          G2Artwork({
                            imageUrl: '',
                            fixedSize: WhaleTheme.THUMB_SM,
                            radius: WhaleTheme.RADIUS_ARTWORK,
                            placeholderIcon: $r('sys.symbol.music_fill'),
                            iconSize: 20
                          })

                          Column({ space: WhaleTheme.GAP_TEXT_V }) {
                            Text(local.title)
                              .fontSize(WhaleTheme.BODY_M)
                              .fontWeight(this.currentTrack?.raw_id === local.file_path ? FontWeight.Bold : FontWeight.Medium)
                              .fontColor(
                                this.currentTrack?.raw_id === local.file_path
                                  ? WhaleTheme.ACCENT_PRIMARY
                                  : WhaleTheme.TEXT_PRIMARY
                              )
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                            Text(
                              local.album
                                ? `${local.artist} · ${local.album} · ${local.format.toUpperCase()}`
                                : `${local.artist} · ${local.format.toUpperCase()} · ${WhaleTheme.formatBytes(local.file_size)}`
                            )
                              .fontSize(WhaleTheme.BODY_S)
                              .fontColor(WhaleTheme.TEXT_SECONDARY)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                          }
                          .layoutWeight(1)
                          .alignItems(HorizontalAlign.Start)

                          Text(WhaleTheme.formatDurationSec(local.duration_sec))
                            .fontSize(WhaleTheme.CAPTION_L)
                            .fontColor(WhaleTheme.TEXT_MUTED)
                        }
                        .width('100%')
                        .constraintSize({ minHeight: WhaleTheme.LIST_ROW_MEDIA - 16 })
                      }
                      .width('100%')
                      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                      .backgroundColor(
                        this.currentTrack?.raw_id === local.file_path
                          ? WhaleTheme.ACCENT_SOFT
                          : Color.Transparent
                      )
                      .borderRadius(WhaleTheme.RADIUS_MD)
                      .onClick(() => {
                        WhaleStore.get().playLocalTrack(local, this.localTracks);
                      })

                      if (idx < this.localTracks.length - 1) {
                        Divider()
                          .color(WhaleTheme.DIVIDER)
                          .strokeWidth(0.5)
                          .margin({ left: 72, right: 12 })
                      }
                    }
                    .width('100%')
                  }, (local: LocalTrack) => local.id)
                }
                .width('100%')
              }
            }
          }

          ListItem() {
            Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      } else {
        Column({ space: WhaleTheme.GAP_MD }) {
          Row({ space: 10 }) {
            Text(`共 ${this.downloads.length} 首 · 缓存 ${WhaleTheme.formatBytes(this.cacheBytes)}`)
              .fontSize(WhaleTheme.BODY_S)
              .fontColor(WhaleTheme.TEXT_SECONDARY)
              .layoutWeight(1)

            G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
              Button('刷新')
                .height(WhaleTheme.TOUCH_MIN)
                .padding({ left: 14, right: 14 })
                .fontSize(WhaleTheme.BODY_S)
                .fontWeight(FontWeight.Medium)
                .fontColor(WhaleTheme.ACCENT_PRIMARY)
                .backgroundColor(WhaleTheme.ACCENT_SOFT)
                .borderRadius(WhaleTheme.RADIUS_LG)
                .onClick(() => {
                  WhaleStore.get().refreshDownloads();
                  WhaleStore.get().refreshCacheSize();
                })
            }
          }
          .width('100%')
          .padding({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint),
            top: this.dedicated ? Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 4 : 0
          })

          if (this.downloads.length === 0) {
            Column() {
              G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                EmptyStateView({
                  icon: $r('sys.symbol.circle_and_arrow_down'),
                  title: '暂无下载任务',
                  subtitle: '在任意歌曲或歌单点击下载后，将在此展示封面、时长与下载进度'
                })
              }
            }
            .padding({
              left: WhaleTheme.pageMargin(this.breakpoint),
              right: WhaleTheme.pageMargin(this.breakpoint)
            })
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            List({ space: WhaleTheme.GAP_CARD }) {
              ListItem() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: { left: 4, right: 4, top: 6, bottom: 6 }
                }) {
                  Column() {
                    ForEach(this.downloads, (task: DownloadTask, idx: number) => {
                      Column() {
                        Button({ type: ButtonType.Normal, stateEffect: true }) {
                          Column({ space: 8 }) {
                            Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
                              G2Artwork({
                                imageUrl: task.artwork_url ?? '',
                                fixedSize: WhaleTheme.THUMB_SM,
                                radius: WhaleTheme.RADIUS_ARTWORK,
                                iconSize: 20
                              })

                              Column({ space: WhaleTheme.GAP_TEXT_V }) {
                                Text(task.title)
                                  .fontSize(WhaleTheme.BODY_M)
                                  .fontWeight(
                                    this.currentTrack?.raw_id === task.final_path && (task.final_path ?? '').length > 0
                                      ? FontWeight.Bold
                                      : FontWeight.Medium
                                  )
                                  .fontColor(
                                    this.currentTrack?.raw_id === task.final_path && (task.final_path ?? '').length > 0
                                      ? WhaleTheme.ACCENT_PRIMARY
                                      : WhaleTheme.TEXT_PRIMARY
                                  )
                                  .maxLines(1)
                                  .textOverflow({ overflow: TextOverflow.Ellipsis })

                                Text(this.downloadSubtitle(task))
                                  .fontSize(WhaleTheme.BODY_S)
                                  .fontColor(
                                    task.state === 'failed'
                                      ? WhaleTheme.ACCENT_ROSE
                                      : WhaleTheme.TEXT_SECONDARY
                                  )
                                  .maxLines(1)
                                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                              }
                              .layoutWeight(1)
                              .alignItems(HorizontalAlign.Start)

                              Text(WhaleTheme.formatDurationSec(task.duration_sec))
                                .fontSize(WhaleTheme.CAPTION_L)
                                .fontColor(WhaleTheme.TEXT_MUTED)

                              if (task.state === 'downloading' || task.state === 'pending') {
                                Button('暂停')
                                  .height(WhaleTheme.TOUCH_MIN)
                                  .padding({ left: 12, right: 12 })
                                  .fontSize(WhaleTheme.BODY_S)
                                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                                  .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                                  .borderRadius(WhaleTheme.RADIUS_LG)
                                  .onClick(async () => {
                                    await WhaleCoreBridge.pauseDownload(task.id);
                                    WhaleStore.get().refreshDownloads();
                                  })
                              } else if (task.state === 'paused' || task.state === 'failed') {
                                Button(task.state === 'failed' ? '重试' : '继续')
                                  .height(WhaleTheme.TOUCH_MIN)
                                  .padding({ left: 12, right: 12 })
                                  .fontSize(WhaleTheme.BODY_S)
                                  .fontColor('#FFFFFF')
                                  .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                                  .borderRadius(WhaleTheme.RADIUS_LG)
                                  .onClick(async () => {
                                    await WhaleCoreBridge.resumeDownload(task.id);
                                    WhaleStore.get().refreshDownloads();
                                    if (task.state === 'failed' && task.error_msg) {
                                      WhaleStore.get().showToast(`正在重试：${task.title}`);
                                    }
                                  })
                              }

                              if (task.state !== 'completed' && task.state !== 'cancelled') {
                                Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                                  SymbolGlyph($r('sys.symbol.xmark'))
                                    .fontSize(14)
                                    .fontColor([WhaleTheme.TEXT_SECONDARY])
                                }
                                .width(WhaleTheme.TOUCH_MIN)
                                .height(WhaleTheme.TOUCH_MIN)
                                .accessibilityText('取消下载')
                                .onClick(async () => {
                                  await WhaleCoreBridge.cancelDownload(task.id);
                                  WhaleStore.get().refreshDownloads();
                                })
                              }
                            }
                            .width('100%')
                            .constraintSize({ minHeight: WhaleTheme.LIST_ROW_MEDIA - 16 })

                            if (task.state === 'downloading' || task.state === 'pending' || task.state === 'paused') {
                              Progress({ value: this.progressPercent(task), total: 100, type: ProgressType.Linear })
                                .width('100%')
                                .height(3)
                                .color(this.stateColor(task.state))
                                .backgroundColor(WhaleTheme.DIVIDER)
                            }
                          }
                          .width('100%')
                        }
                        .width('100%')
                        .padding({ left: 12, right: 8, top: 8, bottom: 8 })
                        .backgroundColor(
                          this.currentTrack?.raw_id === task.final_path && (task.final_path ?? '').length > 0
                            ? WhaleTheme.ACCENT_SOFT
                            : Color.Transparent
                        )
                        .borderRadius(WhaleTheme.RADIUS_MD)
                        .onClick(() => {
                          if (task.state === 'completed') {
                            this.playDownloadedTask(task);
                          } else if (task.state === 'failed' && task.error_msg) {
                            WhaleStore.get().showError(task.error_msg);
                          }
                        })

                        if (idx < this.downloads.length - 1) {
                          Divider()
                            .color(WhaleTheme.DIVIDER)
                            .strokeWidth(0.5)
                            .margin({ left: 72, right: 12 })
                        }
                      }
                      .width('100%')
                    }, (task: DownloadTask) => `${task.id}_${task.state}_${task.received_bytes}_${task.artwork_url ?? ''}`)
                  }
                  .width('100%')
                }
              }

              ListItem() {
                Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
              }
            }
            .width('100%')
            .layoutWeight(1)
            .padding({
              left: WhaleTheme.pageMargin(this.breakpoint),
              right: WhaleTheme.pageMargin(this.breakpoint)
            })
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
          }
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WhaleTheme.PAGE_BG)
  }
}
