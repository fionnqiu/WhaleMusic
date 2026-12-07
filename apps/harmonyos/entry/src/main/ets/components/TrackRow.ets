import { Playlist, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';

/**
 * Apple Music 风格歌曲列表项：圆角小封面 + 主副标题 + 时长 + 收藏与操作菜单。
 */
@Component
export struct TrackRow {
  @Prop track: Track = {
    uid: '',
    plugin_id: '',
    raw_id: '',
    title: '',
    artist: '',
    extra_json: '{}'
  };
  @Prop isActive: boolean = false;
  @StorageProp('wm_favoriteUids') favoriteUids: string[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @State private pressed: boolean = false;
  onPlay?: () => void;
  onNotify?: (msg: string) => void;

  private isFav(): boolean {
    return this.favoriteUids.indexOf(this.track.uid) !== -1;
  }

  @Builder
  TrackContextMenu() {
    Menu() {
      MenuItem({ content: '立即播放' })
        .onClick(() => {
          if (this.onPlay !== undefined) {
            this.onPlay();
          } else {
            WhaleStore.get().playTrack(this.track);
          }
        })
      MenuItem({ content: this.isFav() ? '取消喜欢' : '添加到「我喜欢」' })
        .onClick(() => {
          WhaleStore.get().toggleFavorite(this.track);
        })
      MenuItem({ content: '下载歌曲（优先无损）' })
        .onClick(async () => {
          try {
            await WhaleCoreBridge.enqueueDownload([this.track], 'super');
            WhaleStore.get().refreshDownloads();
            if (this.onNotify !== undefined) {
              this.onNotify(`已加入下载队列：${this.track.title}`);
            }
          } catch (err) {
            if (this.onNotify !== undefined) {
              this.onNotify(err instanceof Error ? err.message : String(err));
            }
          }
        })
      if (this.playlists.length > 0) {
        MenuItem({ content: '添加到歌单', builder: (): void => this.PlaylistSubMenu() })
      }
    }
  }

  @Builder
  PlaylistSubMenu() {
    Menu() {
      ForEach(this.playlists, (pl: Playlist) => {
        MenuItem({ content: pl.name })
          .onClick(async () => {
            try {
              await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.track]);
              WhaleStore.get().refreshPlaylists();
              if (this.onNotify !== undefined) {
                this.onNotify(`已添加到歌单「${pl.name}」`);
              }
            } catch (err) {
              if (this.onNotify !== undefined) {
                this.onNotify(err instanceof Error ? err.message : String(err));
              }
            }
          })
      }, (pl: Playlist) => pl.id)
    }
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Stack({ alignContent: Alignment.Center }) {
          if (this.track.artwork_url && this.track.artwork_url.length > 0) {
            Image(this.track.artwork_url)
              .width(48)
              .height(48)
              .objectFit(ImageFit.Cover)
              .borderRadius(8)
              .clip(true)
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.music_fill'))
                .fontSize(20)
                .fontColor([ImmersiveLight.ACCENT_PRIMARY])
            }
            .width(48)
            .height(48)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(ImmersiveLight.ACCENT_SOFT)
            .borderRadius(8)
            .clip(true)
          }
        }

        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(this.track.title)
              .fontSize(15)
              .fontWeight(this.isActive ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.isActive ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_PRIMARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')

          Row({ space: 6 }) {
            Text(this.track.plugin_id)
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(ImmersiveLight.ACCENT_PRIMARY)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .backgroundColor(ImmersiveLight.ACCENT_SOFT)
              .borderRadius(5)
            Text(this.track.album ? `${this.track.artist} · ${this.track.album}` : this.track.artist)
              .fontSize(12)
              .fontColor(ImmersiveLight.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Text(ImmersiveLight.formatDurationSec(this.track.duration_sec))
          .fontSize(12)
          .fontColor(ImmersiveLight.TEXT_MUTED)

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.isFav() ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
            .fontSize(16)
            .fontColor([this.isFav() ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_SECONDARY])
        }
        .width(34)
        .height(34)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          WhaleStore.get().toggleFavorite(this.track);
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.ellipsis_circle'))
            .fontSize(17)
            .fontColor([ImmersiveLight.TEXT_SECONDARY])
        }
        .width(34)
        .height(34)
        .backgroundColor(Color.Transparent)
        .bindMenu(this.TrackContextMenu())
      }
      .width('100%')
      .padding({ left: 10, right: 8, top: 10, bottom: 10 })

      Divider()
        .color(ImmersiveLight.DIVIDER)
        .strokeWidth(0.5)
        .margin({ left: 70, right: 10 })
    }
    .width('100%')
    .backgroundColor(this.isActive ? ImmersiveLight.ACCENT_SOFT : Color.Transparent)
    .borderRadius(12)
    .clip(true)
    .scale({ x: this.pressed ? 0.985 : 1, y: this.pressed ? 0.985 : 1 })
    .animation({ curve: ImmersiveLight.SPRING_GESTURE })
    .onTouch((ev: TouchEvent) => {
      if (ev.type === TouchType.Down) {
        this.pressed = true;
      } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => {
      if (this.onPlay !== undefined) {
        this.onPlay();
      } else {
        WhaleStore.get().playTrack(this.track);
      }
    })
  }
}
