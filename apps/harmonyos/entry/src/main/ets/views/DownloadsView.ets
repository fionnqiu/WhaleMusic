import { DownloadTask, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';

/**
 * Downloads manager view displaying live progress bars, speed/bytes,
 * pause/resume/cancel controls, and playback of completed local files.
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

  private stateColor(state: string): string {
    switch (state) {
      case 'completed':
        return ImmersiveLight.ACCENT_EMERALD;
      case 'downloading':
        return ImmersiveLight.ACCENT_PRIMARY;
      case 'paused':
        return ImmersiveLight.ACCENT_AMBER;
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
          Text('Download Queue')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
          Text(`${this.downloads.length} tasks · Stream cache ${ImmersiveLight.formatBytes(this.cacheBytes)}`)
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Button('Refresh')
          .height(32)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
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
          .fontColor(ImmersiveLight.ACCENT_ROSE)
          .padding({ left: 16, right: 16 })
      }

      if (this.downloads.length === 0) {
        Column({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
            .fontSize(42)
            .fontColor([ImmersiveLight.TEXT_MUTED])
          Text('No downloads yet')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
          Text('Use the download button on any track or sheet to save offline audio.')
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
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Text(task.state.toUpperCase())
                    .fontSize(10)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.stateColor(task.state))
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor('#10000000')
                    .borderRadius(8)
                }
                .width('100%')

                Progress({ value: this.progressPercent(task), total: 100, type: ProgressType.Linear })
                  .color(this.stateColor(task.state))
                  .width('100%')

                Row({ space: 8 }) {
                  Text(
                    task.total_bytes !== undefined
                      ? `${ImmersiveLight.formatBytes(task.received_bytes)} / ${ImmersiveLight.formatBytes(task.total_bytes)}`
                      : ImmersiveLight.formatBytes(task.received_bytes)
                  )
                    .fontSize(11)
                    .fontColor(ImmersiveLight.TEXT_MUTED)
                    .layoutWeight(1)

                  if (task.state === 'downloading' || task.state === 'pending') {
                    Button('Pause')
                      .height(28)
                      .fontSize(11)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                      .backgroundColor('#10000000')
                      .onClick(async () => {
                        await WhaleCoreBridge.pauseDownload(task.id);
                        WhaleStore.get().refreshDownloads();
                      })
                  } else if (task.state === 'paused' || task.state === 'failed') {
                    Button('Resume')
                      .height(28)
                      .fontSize(11)
                      .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                      .onClick(async () => {
                        await WhaleCoreBridge.resumeDownload(task.id);
                        WhaleStore.get().refreshDownloads();
                      })
                  } else if (task.state === 'completed' && task.final_path) {
                    Button('Play')
                      .height(28)
                      .fontSize(11)
                      .backgroundColor(ImmersiveLight.ACCENT_EMERALD)
                      .onClick(() => {
                        this.playDownloadedTask(task);
                      })
                  }

                  Button('Cancel')
                    .height(28)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.ACCENT_ROSE)
                    .backgroundColor('#12F43F5E')
                    .onClick(async () => {
                      try {
                        await WhaleCoreBridge.cancelDownload(task.id);
                        WhaleStore.get().refreshDownloads();
                      } catch (err) {
                        this.statusMsg = err instanceof Error ? err.message : String(err);
                      }
                    })
                }
                .width('100%')

                if (task.error_msg && task.error_msg.length > 0) {
                  Text(task.error_msg)
                    .fontSize(11)
                    .fontColor(ImmersiveLight.ACCENT_ROSE)
                }
              }
              .width('100%')
              .padding(14)
              .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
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
  }
}
