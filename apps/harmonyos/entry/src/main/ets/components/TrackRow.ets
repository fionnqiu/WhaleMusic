import { Playlist, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';

/**
 * Reusable track row with G2 rounded artwork, metadata, favorite toggle,
 * download trigger, and native context menu for playlist assignment.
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
      MenuItem({ content: 'Play Now' })
        .onClick(() => {
          if (this.onPlay !== undefined) {
            this.onPlay();
          } else {
            WhaleStore.get().playTrack(this.track);
          }
        })
      MenuItem({ content: this.isFav() ? 'Remove Favorite' : 'Add to Favorites' })
        .onClick(() => {
          WhaleStore.get().toggleFavorite(this.track);
        })
      MenuItem({ content: 'Download Track' })
        .onClick(async () => {
          try {
            await WhaleCoreBridge.enqueueDownload([this.track], 'super');
            WhaleStore.get().refreshDownloads();
            if (this.onNotify !== undefined) {
              this.onNotify(`Queued download: ${this.track.title}`);
            }
          } catch (err) {
            if (this.onNotify !== undefined) {
              this.onNotify(err instanceof Error ? err.message : String(err));
            }
          }
        })
      if (this.playlists.length > 0) {
        MenuItem({ content: 'Add to Playlist', builder: (): void => this.PlaylistSubMenu() })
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
                this.onNotify(`Added to ${pl.name}`);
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
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        if (this.track.artwork_url && this.track.artwork_url.length > 0) {
          Image(this.track.artwork_url)
            .width(48)
            .height(48)
            .objectFit(ImageFit.Cover)
            .borderRadius(ImmersiveLight.RADIUS_SMALL)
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
          .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
          .borderRadius(ImmersiveLight.RADIUS_SMALL)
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
            .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
            .borderRadius(6)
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
          .fontColor([this.isFav() ? ImmersiveLight.ACCENT_ROSE : ImmersiveLight.TEXT_SECONDARY])
      }
      .width(34)
      .height(34)
      .backgroundColor(Color.Transparent)
      .onClick(() => {
        WhaleStore.get().toggleFavorite(this.track);
      })

      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.circle_and_arrow_down'))
          .fontSize(16)
          .fontColor([ImmersiveLight.TEXT_SECONDARY])
      }
      .width(34)
      .height(34)
      .backgroundColor(Color.Transparent)
      .bindMenu(this.TrackContextMenu())
    }
    .width('100%')
    .padding({ left: 12, right: 10, top: 10, bottom: 10 })
    .backgroundColor(this.isActive ? '#EEF4FF' : ImmersiveLight.SURFACE_CARD_LIGHT)
    .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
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
