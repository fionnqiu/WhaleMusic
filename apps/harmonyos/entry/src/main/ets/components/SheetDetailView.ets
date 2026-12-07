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
 * Navigation destination showing a TopList or Recommended MusicSheet's tracks
 * with "Play All" and "Download All" actions.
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
          Text('Loading tracks...')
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
            .fontColor(ImmersiveLight.ACCENT_ROSE)
            .textAlign(TextAlign.Center)
          Button('Retry')
            .onClick(() => {
              this.loadDetail();
            })
        }
        .padding(24)
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          ListItem() {
            Row({ space: 14 }) {
              if ((this.sheet?.cover_url ?? this.param.coverUrl ?? '').length > 0) {
                Image(this.sheet?.cover_url ?? this.param.coverUrl)
                  .width(96)
                  .height(96)
                  .objectFit(ImageFit.Cover)
                  .borderRadius(ImmersiveLight.RADIUS_CARD)
                  .clip(true)
              } else {
                Column() {
                  SymbolGlyph($r('sys.symbol.music_note_list'))
                    .fontSize(36)
                    .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                }
                .width(96)
                .height(96)
                .justifyContent(FlexAlign.Center)
                .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                .borderRadius(ImmersiveLight.RADIUS_CARD)
                .clip(true)
              }

              Column({ space: 6 }) {
                Text(this.sheet?.title ?? this.param.title)
                  .fontSize(19)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if ((this.sheet?.artist ?? '').length > 0) {
                  Text(this.sheet?.artist ?? '')
                    .fontSize(13)
                    .fontColor(ImmersiveLight.TEXT_SECONDARY)
                }
                Text(`${this.tracks().length} tracks · ${this.param.pluginId}`)
                  .fontSize(12)
                  .fontColor(ImmersiveLight.TEXT_MUTED)
                Row({ space: 8 }) {
                  Button('Play All')
                    .height(34)
                    .fontSize(13)
                    .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
                    .onClick(() => {
                      const list = this.tracks();
                      if (list.length > 0) {
                        WhaleStore.get().playTrack(list[0], list);
                      }
                    })
                  Button('Download All')
                    .height(34)
                    .fontSize(13)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                    .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                    .onClick(async () => {
                      const list = this.tracks();
                      if (list.length > 0) {
                        try {
                          await WhaleCoreBridge.enqueueDownload(list, 'super');
                          WhaleStore.get().refreshDownloads();
                          this.statusMsg = `Queued ${list.length} tracks`;
                        } catch (err) {
                          this.statusMsg = err instanceof Error ? err.message : String(err);
                        }
                      }
                    })
                }
                .margin({ top: 4 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(16)
            .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_CARD)
            .clip(true)
          }

          if (this.statusMsg.length > 0) {
            ListItem() {
              Text(this.statusMsg)
                .fontSize(12)
                .fontColor(ImmersiveLight.ACCENT_EMERALD)
                .padding({ left: 8 })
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
            Column().height(140)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16, top: 8 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.SURFACE_BG_LIGHT)
  }
}
