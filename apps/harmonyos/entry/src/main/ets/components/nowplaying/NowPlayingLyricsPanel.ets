import { LyricLine } from '../../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../../theme/WhaleTheme';
import { SmoothCorner } from '../../theme/SmoothCorner';
import { WhaleStore } from '../../state/WhaleStore';

/**
 * 虚拟化歌词行数据源：配合 `LazyForEach` 与稳定键按需渲染可视区歌词行。
 */
export class LyricDataSource implements IDataSource {
  private lines: LyricLine[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.lines.length;
  }

  getData(index: number): LyricLine {
    return this.lines[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) === -1) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }

  replaceAll(next: LyricLine[]): void {
    this.lines = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}

/**
 * 全屏歌词面板（`LazyForEach` + 稳定键 + 无 layout animation 抖动）：
 * - 键生成器仅依赖 `${line.time_ms}_${idx}`，避免主题/字号切换触发整表重建；
 * - 使用字号与颜色直接切换高亮，不动画 `fontSize`/`lineHeight` 避免滚动重排卡顿。
 */
@Component
export struct NowPlayingLyricsPanel {
  @Prop @Watch('onLyricsPropChanged') lyricLines: LyricLine[] = [];
  @Prop @Watch('onActiveIdxChanged') activeLyricIdx: number = -1;
  @Prop lyricOffsetMs: number = 0;
  @Prop lyricSizeLevel: number = 1;
  @Prop showTranslation: boolean = true;
  @Prop showLyricDrawer: boolean = false;
  @Prop isVisibleOnScreen: boolean = false;
  @Prop textPrimary: ResourceColor = '#FFFFFF';
  @Prop textSecondary: ResourceColor = '#B8C2D4';
  @Prop textMuted: ResourceColor = '#78849B';
  @Prop iconPrimary: ResourceColor = '#FFFFFF';
  @Prop iconSoftBg: ResourceColor = '#1FFFFFFF';
  @Prop iconActiveBg: ResourceColor = '#333B9EFF';
  @Prop accentColor: ResourceColor = '#3B9EFF';
  @Prop buttonMarginRight: number = 22;
  @Prop buttonMarginBottom: number = 10;
  onOpenSettings?: () => void;

  private lyricDataSource: LyricDataSource = new LyricDataSource();
  private lyricScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.lyricDataSource.replaceAll(this.lyricLines);
  }

  onLyricsPropChanged(): void {
    this.lyricDataSource.replaceAll(this.lyricLines);
  }

  onActiveIdxChanged(): void {
    if (this.activeLyricIdx >= 0 && this.isVisibleOnScreen) {
      try {
        this.lyricScroller.scrollToIndex(this.activeLyricIdx, true, ScrollAlign.CENTER);
      } catch (_err) {
        // 切歌瞬间索引尚未对齐时安全忽略
      }
    }
  }

  private lyricActiveFontSize(): number {
    switch (this.lyricSizeLevel) {
      case 0:
        return 19;
      case 2:
        return 24;
      case 3:
        return 27;
      default:
        return 21;
    }
  }

  private lyricNormalFontSize(): number {
    switch (this.lyricSizeLevel) {
      case 0:
        return 15;
      case 2:
        return 19;
      case 3:
        return 21;
      default:
        return 17;
    }
  }

  private lyricTransFontSize(active: boolean): number {
    if (active) {
      return Math.max(12, this.lyricActiveFontSize() - 6);
    }
    return Math.max(11, this.lyricNormalFontSize() - 3);
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.lyricLines.length === 0) {
        Column({ space: 12 }) {
          SymbolGlyph($r('sys.symbol.lyrics_square'))
            .fontSize(40)
            .fontColor([this.textMuted])
            .accessibilityLevel('no')
          Text($r('app.string.empty_no_lyrics'))
            .fontSize(WhaleTheme.BODY_M)
            .fontColor(this.textSecondary)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 16, scroller: this.lyricScroller }) {
          LazyForEach(this.lyricDataSource, (line: LyricLine, idx: number) => {
            ListItem() {
              Column({ space: 4 }) {
                Text(line.text)
                  .fontSize(idx === this.activeLyricIdx ? this.lyricActiveFontSize() : this.lyricNormalFontSize())
                  .fontWeight(idx === this.activeLyricIdx ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(idx === this.activeLyricIdx ? this.textPrimary : this.textMuted)
                  .lineHeight((idx === this.activeLyricIdx ? this.lyricActiveFontSize() : this.lyricNormalFontSize()) * 1.42)
                  .textAlign(TextAlign.Start)

                if (this.showTranslation && line.translation && line.translation.length > 0) {
                  Text(line.translation)
                    .fontSize(this.lyricTransFontSize(idx === this.activeLyricIdx))
                    .fontColor(idx === this.activeLyricIdx ? this.textSecondary : this.textMuted)
                    .textAlign(TextAlign.Start)
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .borderRadius(WhaleTheme.RADIUS_SM)
              .accessibilityText(
                this.showTranslation && line.translation && line.translation.length > 0
                  ? `${line.text}，${line.translation}`
                  : line.text
              )
              .onClick(() => {
                WhaleStore.get().seekTo(Math.max(0, line.time_ms - this.lyricOffsetMs));
              })
            }
          }, (line: LyricLine, idx: number) => `${line.time_ms}_${idx}`)
        }
        .width('100%')
        .height('100%')
        .cachedCount(8)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentStartOffset(16)
        .contentEndOffset(36)
      }

      Button({ type: ButtonType.Normal, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.lyrics_square'))
          .fontSize(21)
          .fontColor([this.showLyricDrawer ? this.accentColor : this.iconPrimary])
      }
      .width(38)
      .height(38)
      .padding(0)
      .responseRegion({ x: -3, y: -3, width: 44, height: 44 })
      .backgroundColor(this.showLyricDrawer ? this.iconActiveBg : this.iconSoftBg)
      .borderRadius(10)
      .clipShape(SmoothCorner.createClipShape(38, 38, 10))
      .margin({ right: this.buttonMarginRight, bottom: this.buttonMarginBottom })
      .accessibilityText('歌词设置')
      .onClick(() => {
        if (this.onOpenSettings !== undefined) {
          this.onOpenSettings();
        }
      })
    }
    .width('100%')
    .height('100%')
  }
}
