import { PlayableSource, Track } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';

/**
 * Floating Immersive Light (THIN) MiniPlayer capsule hovering above the bottom Tabs.
 * Supports tap-to-open NowPlayingSheet and horizontal swipe for next/previous track.
 */
@Component
export struct MiniPlayerBar {
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('wm_currentSource') currentSource: PlayableSource | null = null;
  @StorageProp('wm_isPlaying') isPlaying: boolean = false;
  @StorageProp('wm_isBuffering') isBuffering: boolean = false;
  @StorageProp('wm_positionMs') positionMs: number = 0;
  @StorageProp('wm_durationMs') durationMs: number = 0;
  @StorageLink('wm_showNowPlaying') showNowPlaying: boolean = false;
  @State private dragOffsetX: number = 0;
  @State private pressed: boolean = false;

  private progressRatio(): number {
    if (this.durationMs <= 0) {
      return 0;
    }
    return Math.min(1, Math.max(0, this.positionMs / this.durationMs));
  }

  build() {
    if (this.currentTrack !== null) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Row({ space: 12 }) {
          if (this.currentTrack.artwork_url && this.currentTrack.artwork_url.length > 0) {
            Image(this.currentTrack.artwork_url)
              .width(44)
              .height(44)
              .objectFit(ImageFit.Cover)
              .borderRadius(ImmersiveLight.RADIUS_SMALL)
              .clip(true)
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.music_fill'))
                .fontSize(20)
                .fontColor([ImmersiveLight.ACCENT_PRIMARY])
            }
            .width(44)
            .height(44)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
            .borderRadius(ImmersiveLight.RADIUS_SMALL)
            .clip(true)
          }

          Column({ space: 2 }) {
            Row({ space: 6 }) {
              Text(this.currentTrack.title)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(ImmersiveLight.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)

              if (this.currentSource !== null) {
                Text(
                  this.currentSource.fallback_used
                    ? `FB · ${ImmersiveLight.qualityShortBadge(this.currentSource.quality)}`
                    : ImmersiveLight.qualityShortBadge(this.currentSource.quality)
                )
                  .fontSize(10)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(
                    this.currentSource.fallback_used ? '#B45309' : ImmersiveLight.ACCENT_PRIMARY
                  )
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor(
                    this.currentSource.fallback_used ? '#FEF3C7' : ImmersiveLight.SURFACE_TINT_LIGHT
                  )
                  .borderRadius(8)
              }
            }
            .width('100%')

            Text(this.currentTrack.artist)
              .fontSize(12)
              .fontColor(ImmersiveLight.TEXT_SECONDARY)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Button({ type: ButtonType.Circle }) {
            if (this.isBuffering) {
              LoadingProgress()
                .width(20)
                .height(20)
                .color(ImmersiveLight.ACCENT_PRIMARY)
            } else {
              SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
                .fontSize(20)
                .fontColor([ImmersiveLight.TEXT_PRIMARY])
            }
          }
          .width(38)
          .height(38)
          .backgroundColor('#14000000')
          .onClick(() => {
            WhaleStore.get().togglePlayPause();
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(18)
              .fontColor([ImmersiveLight.TEXT_PRIMARY])
          }
          .width(36)
          .height(36)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            WhaleStore.get().playNext();
          })
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 10 })

        // Subtle bottom progress hairline inside the capsule
        Row() {
          Row()
            .width(`${(this.progressRatio() * 100).toFixed(1)}%`)
            .height(2.5)
            .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
            .borderRadius(2)
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 2 })
      }
      .width('100%')
      .constraintSize({ maxWidth: 680 })
      .backgroundColor('#E6FFFFFF')
      .systemMaterial(ImmersiveLight.createThinMaterial(true))
      .borderRadius(ImmersiveLight.RADIUS_PILL)
      .clip(true)
      .shadow({ radius: 22, color: '#1F0F172A', offsetY: 8 })
      .translate({ x: this.dragOffsetX })
      .scale({ x: this.pressed ? 0.98 : 1, y: this.pressed ? 0.98 : 1 })
      .animation({ curve: ImmersiveLight.SPRING_GESTURE })
      .onTouch((ev: TouchEvent) => {
        if (ev.type === TouchType.Down) {
          this.pressed = true;
        } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
          this.pressed = false;
        }
      })
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal, distance: 12 })
          .onActionUpdate((event: GestureEvent) => {
            this.dragOffsetX = Math.max(-72, Math.min(72, event.offsetX * 0.45));
          })
          .onActionEnd((event: GestureEvent) => {
            if (event.offsetX < -48) {
              WhaleStore.get().playNext();
            } else if (event.offsetX > 48) {
              WhaleStore.get().playPrevious();
            }
            this.dragOffsetX = 0;
          })
      )
      .onClick(() => {
        this.showNowPlaying = true;
      })
    }
  }
}
