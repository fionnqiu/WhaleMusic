import { PlayableSource, Track } from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';

/**
 * Apple Music 风格悬浮迷你播控胶囊，悬停于底部页签上方。
 * 使用自适应背板与高对比度文本色，支持点击展开沉浸播放页及左右滑动切歌。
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

  private badgeText(src: PlayableSource): string {
    const q = ImmersiveLight.qualityShortBadge(src.quality);
    if (src.is_local) {
      return `本地 · ${q}`;
    }
    if (src.fallback_used) {
      return `换源 · ${q}`;
    }
    return q;
  }

  build() {
    if (this.currentTrack !== null) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Row({ space: 12 }) {
          if (this.currentTrack.artwork_url && this.currentTrack.artwork_url.length > 0) {
            Image(this.currentTrack.artwork_url)
              .width(42)
              .height(42)
              .objectFit(ImageFit.Cover)
              .borderRadius(8)
              .clip(true)
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.music_fill'))
                .fontSize(19)
                .fontColor([ImmersiveLight.ACCENT_PRIMARY])
            }
            .width(42)
            .height(42)
            .justifyContent(FlexAlign.Center)
            .backgroundColor(ImmersiveLight.ACCENT_SOFT)
            .borderRadius(8)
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
                Text(this.badgeText(this.currentSource))
                  .fontSize(10)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(
                    this.currentSource.fallback_used
                      ? ImmersiveLight.BADGE_WARN_TEXT
                      : ImmersiveLight.ACCENT_PRIMARY
                  )
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .backgroundColor(
                    this.currentSource.fallback_used
                      ? ImmersiveLight.BADGE_WARN_BG
                      : ImmersiveLight.ACCENT_SOFT
                  )
                  .borderRadius(6)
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
                .width(18)
                .height(18)
                .color(ImmersiveLight.ACCENT_PRIMARY)
            } else {
              SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
                .fontSize(19)
                .fontColor([ImmersiveLight.TEXT_PRIMARY])
            }
          }
          .width(36)
          .height(36)
          .backgroundColor(ImmersiveLight.SURFACE_CARD)
          .onClick(() => {
            WhaleStore.get().togglePlayPause();
          })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(17)
              .fontColor([ImmersiveLight.TEXT_PRIMARY])
          }
          .width(34)
          .height(34)
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            WhaleStore.get().playNext();
          })
        }
        .width('100%')
        .padding({ left: 10, right: 8, top: 8, bottom: 10 })

        // 底部播放进度细线
        Row() {
          Row()
            .width(`${(this.progressRatio() * 100).toFixed(1)}%`)
            .height(2)
            .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
            .borderRadius(1)
        }
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 2 })
      }
      .width('100%')
      .constraintSize({ maxWidth: 680 })
      .backgroundColor(ImmersiveLight.SURFACE_FLOATING)
      .systemMaterial(ImmersiveLight.createThinMaterial(true))
      .borderRadius(16)
      .border({ width: 0.5, color: ImmersiveLight.DIVIDER })
      .clip(true)
      .shadow({ radius: 18, color: '#24000000', offsetY: 6 })
      .translate({ x: this.dragOffsetX })
      .scale({ x: this.pressed ? 0.985 : 1, y: this.pressed ? 0.985 : 1 })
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
