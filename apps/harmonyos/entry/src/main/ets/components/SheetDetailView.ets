import { MusicSheet, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';
import { TrackRow } from './TrackRow';

export interface SheetNavParam {
  pluginId: string;
  title: string;
  coverUrl?: string;
  extraJson: string;
  isTopList: boolean;
  preloadedSheet?: MusicSheet;
}

/**
 * Apple Music 编辑式歌单与榜单详情页：居中大图封面 + 双胶囊主操作按钮 + 曲目列表。
 */
@Component
export struct SheetDetailView {
  @Prop param: SheetNavParam = {
    pluginId: '',
    title: '',
    extraJson: '{}',
    isTopList: false
  };
  @State private sheet: MusicSheet | null = null;
  @State private loading: boolean = true;
  @State private errorMsg: string = '';
  @State private statusMsg: string = '';
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;

  aboutToAppear(): void {
    this.loadDetail();
  }

  private async loadDetail(): Promise<void> {
    if (this.param.preloadedSheet !== undefined && this.param.preloadedSheet.tracks.length > 0) {
      this.sheet = this.param.preloadedSheet;
      this.loading = false;
      return;
    }
    this.loading = true;
    this.errorMsg = '';
    try {
      const result = this.param.isTopList
        ? await WhaleCoreBridge.getTopListDetail(this.param.pluginId, this.param.extraJson, 1)
        : await WhaleCoreBridge.getMusicSheetInfo(this.param.pluginId, this.param.extraJson, 1);
      this.sheet = result;
    } catch (err) {
      this.errorMsg = err instanceof Error ? err.message : String(err);
    } finally {
      this.loading = false;
    }
  }

  private tracks(): Track[] {
    return this.sheet !== null ? this.sheet.tracks : [];
  }

  build() {
    Column() {
      if (this.loading) {
        Column({ space: 12 }) {
          LoadingProgress().width(36).height(36).color(ImmersiveLight.ACCENT_PRIMARY)
          Text('正在加载曲目列表...')
            .fontSize(14)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.errorMsg.length > 0) {
        Column({ space: 12 }) {
          Text(this.errorMsg)
            .fontSize(14)
            .fontColor(ImmersiveLight.ACCENT_PRIMARY)
            .textAlign(TextAlign.Center)
          Button('重试')
            .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
            .fontColor('#FFFFFF')
            .onClick(() => {
              this.loadDetail();
            })
        }
        .padding(24)
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 4 }) {
          ListItem() {
            Column({ space: 12 }) {
              if ((this.sheet?.cover_url ?? this.param.coverUrl ?? '').length > 0) {
                Image(this.sheet?.cover_url ?? this.param.coverUrl)
                  .width(180)
                  .height(180)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(16)
                  .clip(true)
                  .shadow({ radius: 24, color: '#26000000', offsetY: 10 })
              } else {
                Column() {
                  SymbolGlyph($r('sys.symbol.music_note_list'))
                    .fontSize(52)
                    .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                }
                .width(180)
                .height(180)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(ImmersiveLight.SURFACE_CARD)
                .borderRadius(16)
                .clip(true)
              }

              Text(this.sheet?.title ?? this.param.title)
                .fontSize(21)
                .fontWeight(FontWeight.Bold)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .textAlign(TextAlign.Center)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })

              if ((this.sheet?.artist ?? '').length > 0) {
                Text(this.sheet?.artist ?? '')
                  .fontSize(14)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .fontWeight(FontWeight.Medium)
              }

              Text(`共 ${this.tracks().length} 首 · 来源 ${this.param.pluginId}`)
                .fontSize(12)
                .fontColor(ImmersiveLight.TEXT_MUTED)

              Row({ space: 12 }) {
                Button() {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.play_fill'))
                      .fontSize(15)
                      .fontColor(['#FFFFFF'])
                    Text('播放全部')
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#FFFFFF')
                  }
                }
                .height(42)
                .layoutWeight(1)
                .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                .borderRadius(12)
                .onClick(() => {
                  const list = this.tracks();
                  if (list.length > 0) {
                    WhaleStore.get().playTrack(list[0], list);
                  }
                })

                Button() {
                  Row({ space: 6 }) {
                    SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
                      .fontSize(15)
                      .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                    Text('下载全部')
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  }
                }
                .height(42)
                .layoutWeight(1)
                .backgroundColor(ImmersiveLight.SURFACE_CARD)
                .borderRadius(12)
                .onClick(async () => {
                  const list = this.tracks();
                  if (list.length > 0) {
                    try {
                      await WhaleCoreBridge.enqueueDownload(list, 'super');
                      WhaleStore.get().refreshDownloads();
                      this.statusMsg = `已将 ${list.length} 首歌曲加入下载队列`;
                    } catch (err) {
                      this.statusMsg = err instanceof Error ? err.message : String(err);
                    }
                  }
                })
              }
              .width('100%')
              .margin({ top: 4 })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 16 })
            .alignItems(HorizontalAlign.Center)
          }

          if (this.statusMsg.length > 0) {
            ListItem() {
              Text(this.statusMsg)
                .fontSize(12)
                .fontColor(ImmersiveLight.ACCENT_EMERALD)
                .padding({ left: 12, right: 12, bottom: 6 })
            }
          }

          ForEach(this.tracks(), (track: Track) => {
            ListItem() {
              TrackRow({
                track: track,
                isActive: this.currentTrack?.uid === track.uid,
                onPlay: () => {
                  WhaleStore.get().playTrack(track, this.tracks());
                },
                onNotify: (msg: string) => {
                  this.statusMsg = msg;
                }
              })
            }
          }, (track: Track) => track.uid)

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12, top: 4 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
