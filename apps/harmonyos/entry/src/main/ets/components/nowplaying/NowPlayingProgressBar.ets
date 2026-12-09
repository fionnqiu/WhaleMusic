import { WhaleTheme } from '../../theme/WhaleTheme';
import { WhaleStore } from '../../state/WhaleStore';

/**
 * 独立隔离播放进度条组件：
 * 仅本组件订阅 100-500ms 高频刷新的 `wm_positionMs` / `wm_durationMs`，
 * 避免全屏播放页 `NowPlayingSheet` 随播放进度跳动频繁重建布局树。
 */
@Component
export struct NowPlayingProgressBar {
  @Prop textPrimary: ResourceColor = '#FFFFFF';
  @Prop textSecondary: ResourceColor = '#B8C2D4';
  @Prop sliderTrackColor: ResourceColor = '#28FFFFFF';

  @StorageProp('wm_positionMs') positionMs: number = 0;
  @StorageProp('wm_durationMs') durationMs: number = 0;

  @State private isSeeking: boolean = false;
  @State private seekDraftMs: number = 0;

  build() {
    Column({ space: 2 }) {
      // 保持 36vp 触控高度并固定 trackThickness 与 blockSize，防止拖动回退至细条
      Slider({
        value: this.isSeeking ? this.seekDraftMs : this.positionMs,
        min: 0,
        max: this.durationMs > 0 ? this.durationMs : 1000,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .height(36)
        .trackThickness(8)
        .blockSize({ width: 15, height: 15 })
        .selectedColor(this.textPrimary)
        .trackColor(this.sliderTrackColor)
        .blockColor(this.textPrimary)
        .accessibilityText('播放进度')
        .onChange((value: number, mode: SliderChangeMode) => {
          if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
            this.isSeeking = true;
            this.seekDraftMs = value;
          } else if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.isSeeking = false;
            WhaleStore.get().seekTo(Math.round(value));
          }
        })

      Row() {
        Text(WhaleTheme.formatDurationMs(this.isSeeking ? this.seekDraftMs : this.positionMs))
          .fontSize(WhaleTheme.CAPTION_L)
          .fontColor(this.textSecondary)
        Blank()
        Text(WhaleTheme.formatDurationMs(this.durationMs))
          .fontSize(WhaleTheme.CAPTION_L)
          .fontColor(this.textSecondary)
      }
      .width('100%')
    }
    .width('100%')
  }
}
