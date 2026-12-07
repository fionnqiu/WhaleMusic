import { DownloadTask, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';

/**
 * 下载管理视图：实时进度条、已下载体积/总大小、暂停/继续/取消、失败详情与本地直播。
 */
@Component
export struct DownloadsView {
  @StorageProp('wm_downloads') downloads: DownloadTask[] = [];
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @State private statusMsg: string = '';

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
        return '已完成';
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
        return ImmersiveLight.ACCENT_EMERALD;
      case 'downloading':
        return ImmersiveLight.ACCENT_PRIMARY;
      case 'paused':
        return ImmersiveLight.BADGE_WARN_TEXT;
      case 'failed':
      case 'cancelled':
        return ImmersiveLight.ACCENT_ROSE;
      default:
        return ImmersiveLight.TEXT_SECONDARY;
    }
  }

  private playDownloadedTask(task: DownloadTask): void {
    if (!task.final_path || task.final_path.length === 0) {
      return;
    }
    const track: Track = {
      uid: `download:${task.id}`,
      plugin_id: 'local',
      raw_id: task.final_path,
      title: task.title,
      artist: task.artist,
      extra_json: '{}'
    };
    WhaleStore.get().playTrack(track, [track]);
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Column({ space: 2 }) {
          Text('下载队列')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
          Text(`共 ${this.downloads.length} 个任务 · 试听缓存 ${ImmersiveLight.formatBytes(this.cacheBytes)}`)
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Button('刷新')
          .height(32)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .backgroundColor(ImmersiveLight.ACCENT_SOFT)
          .onClick(() => {
            WhaleStore.get().refreshDownloads();
            WhaleStore.get().refreshCacheSize();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8 })

      if (this.statusMsg.length > 0) {
        Text(this.statusMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .padding({ left: 16, right: 16 })
      }

      if (this.downloads.length === 0) {
        Column({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
            .fontSize(42)
            .fontColor([ImmersiveLight.TEXT_MUTED])
          Text('暂无下载任务')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
          Text('在任意歌曲或歌单上点击下载，即可离线保存音乐并自动写入封面与歌词标签。')
            .fontSize(13)
            .fontColor(ImmersiveLight.TEXT_MUTED)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 280 })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          ForEach(this.downloads, (task: DownloadTask) => {
            ListItem() {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(task.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${task.artist} · ${ImmersiveLight.qualityShortBadge(task.quality)}`)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                      .maxLines(1)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Text(this.stateLabel(task.state))
                    .fontSize(11)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.stateColor(task.state))
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                    .borderRadius(8)
                }

                Progress({ value: this.progressPercent(task), total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .color(this.stateColor(task.state))
                  .backgroundColor(ImmersiveLight.DIVIDER)

                Row() {
                  Text(
                    task.total_bytes
                      ? `${ImmersiveLight.formatBytes(task.received_bytes)} / ${ImmersiveLight.formatBytes(task.total_bytes)}`
                      : ImmersiveLight.formatBytes(task.received_bytes)
                  )
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_MUTED)
                  Blank()
                  if (task.state === 'downloading' || task.state === 'pending') {
                    Button('暂停')
                      .height(28)
                      .fontSize(11)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                      .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
                      .onClick(async () => {
                        await WhaleCoreBridge.pauseDownload(task.id);
                        WhaleStore.get().refreshDownloads();
                      })
                  } else if (task.state === 'paused' || task.state === 'failed') {
                    Button(task.state === 'failed' ? '重试' : '继续')
                      .height(28)
                      .fontSize(11)
                      .fontColor('#FFFFFF')
                      .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                      .onClick(async () => {
                        await WhaleCoreBridge.resumeDownload(task.id);
                        WhaleStore.get().refreshDownloads();
                      })
                  } else if (task.state === 'completed') {
                    Button('立即播放')
                      .height(28)
                      .fontSize(11)
                      .fontColor('#FFFFFF')
                      .backgroundColor(ImmersiveLight.ACCENT_EMERALD)
                      .onClick(() => {
                        this.playDownloadedTask(task);
                      })
                  }

                  if (task.state !== 'completed' && task.state !== 'cancelled') {
                    Button('取消')
                      .height(28)
                      .fontSize(11)
                      .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                      .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                      .margin({ left: 6 })
                      .onClick(async () => {
                        await WhaleCoreBridge.cancelDownload(task.id);
                        WhaleStore.get().refreshDownloads();
                      })
                  }
                }
                .width('100%')

                if (task.error_msg && task.error_msg.length > 0) {
                  Text(task.error_msg)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                    .maxLines(2)
                }
              }
              .width('100%')
              .padding(14)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(ImmersiveLight.RADIUS_CARD)
              .clip(true)
            }
          }, (task: DownloadTask) => `${task.id}_${task.state}_${task.received_bytes}`)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
