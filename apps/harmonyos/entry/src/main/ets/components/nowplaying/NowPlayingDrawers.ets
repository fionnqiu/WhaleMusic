import {
  curves,
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import {
  Playlist,
  QualityOption,
  Track,
  WhaleCoreBridge
} from '../../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../../theme/WhaleTheme';
import { SmoothCorner } from '../../theme/SmoothCorner';
import { SleepTimerMode, WhaleStore } from '../../state/WhaleStore';
import { G2Artwork } from '../G2Container';
import { ReactiveTrackRow, TrackListDataSource, TrackListEntry } from '../TrackListDataSource';

export type ActionDrawerSubPage = 'root' | 'artist' | 'playlist' | 'download' | 'quality' | 'sleepTimer';

export interface ResolvedArtistTarget {
  name: string;
  id: string;
}

/**
 * 播放队列底部抽屉：
 * - 使用 `TrackListDataSource` + `ReactiveTrackRow` + `LazyForEach` 虚拟化渲染长队列；
 * - 外层 `.shadow` 与内层 `.backgroundEffect` + `.clipShape(createTopClipShape)` 分离，避免阴影被裁切；
 * - 宽屏约束最大宽度 560vp 并居中对齐。
 */
@Component
export struct NowPlayingQueueDrawer {
  @Prop @Watch('onQueuePropsChanged') queue: Track[] = [];
  @Prop @Watch('onQueuePropsChanged') queueIndex: number = -1;
  @Prop @Watch('onFavoriteUidsChanged') favoriteUids: string[] = [];
  @Prop isDarkMode: boolean = false;
  @Prop materialRev: number = 0;
  @Prop bottomSafeVp: number = 24;
  @Prop hostW: number = 390;
  @Prop hostH: number = 844;
  onClose?: () => void;

  @State private dragY: number = 0;
  @State private drawerW: number = 390;
  @State private drawerH: number = 0;

  private dataSource: TrackListDataSource = new TrackListDataSource();
  private lastActiveIdx: number = -1;
  private lastFavoriteSet: Set<string> = new Set();

  aboutToAppear(): void {
    this.rebuildQueueDataSource();
  }

  onQueuePropsChanged(): void {
    if (this.dataSource.totalCount() !== this.queue.length) {
      this.rebuildQueueDataSource();
      return;
    }
    const entries = this.dataSource.getAll();
    let structuralDiff = false;
    for (let i = 0; i < this.queue.length; i++) {
      if (entries[i].track.uid !== this.queue[i].uid) {
        structuralDiff = true;
        break;
      }
    }
    if (structuralDiff) {
      this.rebuildQueueDataSource();
      return;
    }
    // 仅当前曲目高亮变化时 O(1) 原位更新
    if (this.lastActiveIdx >= 0 && this.lastActiveIdx < entries.length) {
      entries[this.lastActiveIdx].isActive = false;
    }
    if (this.queueIndex >= 0 && this.queueIndex < entries.length) {
      entries[this.queueIndex].isActive = true;
    }
    this.lastActiveIdx = this.queueIndex;
  }

  onFavoriteUidsChanged(): void {
    const nextSet = new Set(this.favoriteUids);
    const entries = this.dataSource.getAll();
    for (let i = 0; i < entries.length; i++) {
      const uid = entries[i].track.uid;
      const wasFav = this.lastFavoriteSet.has(uid);
      const isFav = nextSet.has(uid);
      if (wasFav !== isFav) {
        entries[i].isFavorite = isFav;
      }
    }
    this.lastFavoriteSet = nextSet;
  }

  private rebuildQueueDataSource(): void {
    const favSet = new Set(this.favoriteUids);
    this.lastFavoriteSet = favSet;
    this.lastActiveIdx = this.queueIndex;
    const entries: TrackListEntry[] = this.queue.map((item: Track, index: number) =>
      new TrackListEntry(
        item,
        index === this.queueIndex,
        false,
        false,
        index < this.queue.length - 1,
        favSet.has(item.uid)
      )
    );
    this.dataSource.replaceAll(entries);
  }

  private effectiveClipW(): number {
    if (this.drawerW > 0) {
      return this.drawerW;
    }
    return Math.min(560, this.hostW > 0 ? this.hostW : 390);
  }

  build() {
    Column() {
      Column({ space: 10 }) {
        Column({ space: 10 }) {
          Column()
            .width(36)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.isDarkMode ? '#40FFFFFF' : '#33111827')
            .alignSelf(ItemAlign.Center)

          Row() {
            Text(`播放队列（${this.queue.length}）`)
              .fontSize(WhaleTheme.SUBTITLE_L)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Blank()
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(16)
                .fontColor([$r('app.color.text_primary')])
            }
            .width(WhaleTheme.TOUCH_MIN)
            .height(WhaleTheme.TOUCH_MIN)
            .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
            .accessibilityText('关闭播放队列')
            .onClick(() => {
              if (this.onClose !== undefined) {
                this.onClose();
              }
            })
          }
          .width('100%')
          .padding({ left: 20, right: 20 })
        }
        .width('100%')
        .gesture(
          PanGesture({ direction: PanDirection.Down, distance: 6 })
            .onActionUpdate((event: GestureEvent) => {
              this.dragY = Math.max(0, event.offsetY);
            })
            .onActionEnd((event: GestureEvent) => {
              if (this.dragY > 84 || event.velocityY > 560) {
                if (this.onClose !== undefined) {
                  this.onClose();
                }
              } else {
                this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_GESTURE }, () => {
                  this.dragY = 0;
                });
              }
            })
        )

        if (this.queue.length === 0) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.music_note_list'))
              .fontSize(36)
              .fontColor([$r('app.color.text_muted')])
              .accessibilityLevel('no')
            Text('当前播放队列为空')
              .fontSize(WhaleTheme.BODY_M)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: Math.max(20, this.bottomSafeVp + 10) })
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: 0, initialIndex: Math.max(0, this.queueIndex - 2) }) {
            LazyForEach(this.dataSource, (entry: TrackListEntry, idx: number) => {
              ListItem() {
                ReactiveTrackRow({
                  entry: entry,
                  darkSurface: this.isDarkMode,
                  onPlay: () => {
                    WhaleStore.get().playTrack(entry.track, this.queue);
                  }
                })
              }
            }, (entry: TrackListEntry, idx: number) => `${entry.track.uid}#${idx}`)
          }
          .width('100%')
          .padding({ left: 10, right: 10 })
          .layoutWeight(1)
          .cachedCount(6)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .contentEndOffset(Math.max(20, this.bottomSafeVp + 10))
        }
      }
      .width('100%')
      .height('100%')
      .padding({ top: 10 })
      .backgroundColor(Color.Transparent)
      .backgroundEffect(
        this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('sheet', this.isDarkMode) : undefined
      )
      .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
      .border({ width: { top: 0.5 }, color: WhaleTheme.CARD_BORDER })
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = Number(newVal.width);
        const h = Number(newVal.height);
        if (w > 0 && Math.abs(w - this.drawerW) > 0.5) {
          this.drawerW = w;
        }
        if (h > 0 && Math.abs(h - this.drawerH) > 0.5) {
          this.drawerH = h;
        }
      })
      .clipShape(
        SmoothCorner.createTopClipShape(
          this.effectiveClipW(),
          this.drawerH > 0 ? this.drawerH : Math.ceil((this.hostH > 0 ? this.hostH : 844) * 0.72),
          WhaleTheme.RADIUS_XL
        )
      )
    }
    .width('100%')
    .constraintSize({ maxWidth: 560 })
    .height('72%')
    .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('sheet', this.isDarkMode) : undefined)
    .translate({ y: Math.max(0, this.dragY) })
    .transition(WhaleTheme.bottomDrawerTransition())
  }
}

/**
 * 歌词设置底部抽屉：字号、双语翻译、快慢偏移调节。
 */
@Component
export struct NowPlayingLyricSettingsDrawer {
  @Prop @Watch('onSizeStoreChanged') lyricSizeLevel: number = 1;
  @Prop showTranslation: boolean = true;
  @Prop lyricOffsetMs: number = 0;
  @Prop @Watch('onDarkModeChanged') isDarkMode: boolean = false;
  @Prop materialRev: number = 0;
  @Prop bottomSafeVp: number = 24;
  @Prop hostW: number = 390;
  onClose?: () => void;

  @State private dragY: number = 0;
  @State private drawerW: number = 390;
  @State private drawerH: number = 0;
  @State @Watch('onLyricSizeIndexChanged') lyricSizeIndexes: number[] = [1];
  @State private lyricSizeSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '小' },
      { text: '标准' },
      { text: '大' },
      { text: '特大' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: '#CCFFFFFF',
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: '#26FFFFFF',
    selectedBackgroundColor: '#3B9EFF'
  });

  private syncingSizeSeg: boolean = false;

  aboutToAppear(): void {
    this.syncSizeIndexFromStore();
    this.syncLyricSegmentTheme();
  }

  onDarkModeChanged(): void {
    this.syncLyricSegmentTheme();
  }

  onSizeStoreChanged(): void {
    this.syncSizeIndexFromStore();
  }

  onLyricSizeIndexChanged(): void {
    if (this.syncingSizeSeg || this.lyricSizeIndexes.length === 0) {
      return;
    }
    WhaleStore.get().setLyricSizeLevel(this.lyricSizeIndexes[0]);
  }

  private syncSizeIndexFromStore(): void {
    this.syncingSizeSeg = true;
    this.lyricSizeIndexes = [Math.max(0, Math.min(3, this.lyricSizeLevel))];
    this.syncingSizeSeg = false;
  }

  private syncLyricSegmentTheme(): void {
    this.lyricSizeSegmentOptions = SegmentButtonOptions.capsule({
      buttons: [
        { text: '小' },
        { text: '标准' },
        { text: '大' },
        { text: '特大' }
      ] as ItemRestriction<SegmentButtonTextItem>,
      multiply: false,
      fontColor: this.isDarkMode ? '#CCFFFFFF' : '#B3111827',
      selectedFontColor: '#FFFFFF',
      fontSize: 12,
      selectedFontSize: 12,
      fontWeight: FontWeight.Medium,
      selectedFontWeight: FontWeight.Bold,
      backgroundColor: this.isDarkMode ? '#26FFFFFF' : '#14111827',
      selectedBackgroundColor: this.isDarkMode ? '#3B9EFF' : '#0A66FF'
    });
  }

  private lyricSizeLabel(): string {
    switch (this.lyricSizeLevel) {
      case 0:
        return '小';
      case 2:
        return '大';
      case 3:
        return '特大';
      default:
        return '标准';
    }
  }

  private lyricOffsetLabel(): string {
    const sec = this.lyricOffsetMs / 1000;
    if (Math.abs(sec) < 0.05) {
      return '0.0s';
    }
    return `${sec > 0 ? '+' : ''}${sec.toFixed(1)}s`;
  }

  private effectiveClipW(): number {
    if (this.drawerW > 0) {
      return this.drawerW;
    }
    return Math.min(560, this.hostW > 0 ? this.hostW : 390);
  }

  build() {
    Column() {
      Column({ space: 14 }) {
        Column({ space: 10 }) {
          Column()
            .width(36)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.isDarkMode ? '#40FFFFFF' : '#33111827')
            .alignSelf(ItemAlign.Center)

          Row() {
            Text('歌词设置')
              .fontSize(WhaleTheme.SUBTITLE_L)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Blank()
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(15)
                .fontColor([$r('app.color.text_primary')])
            }
            .width(34)
            .height(34)
            .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
            .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
            .accessibilityText('关闭歌词设置')
            .onClick(() => {
              if (this.onClose !== undefined) {
                this.onClose();
              }
            })
          }
          .width('100%')
        }
        .width('100%')
        .gesture(
          PanGesture({ direction: PanDirection.Down, distance: 6 })
            .onActionUpdate((event: GestureEvent) => {
              this.dragY = Math.max(0, event.offsetY);
            })
            .onActionEnd((event: GestureEvent) => {
              if (this.dragY > 84 || event.velocityY > 560) {
                if (this.onClose !== undefined) {
                  this.onClose();
                }
              } else {
                this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_GESTURE }, () => {
                  this.dragY = 0;
                });
              }
            })
        )

        Column({ space: 10 }) {
          Row() {
            Text('歌词大小')
              .fontSize(WhaleTheme.BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Blank()
            Text(this.lyricSizeLabel())
              .fontSize(WhaleTheme.BODY_S)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')

          SegmentButton({
            options: this.lyricSizeSegmentOptions,
            selectedIndexes: $lyricSizeIndexes
          })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
        .borderRadius(WhaleTheme.RADIUS_MD)

        Row() {
          Column({ space: 2 }) {
            Text('双语翻译歌词')
              .fontSize(WhaleTheme.BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text('开启后在原词下方显示译文')
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor($r('app.color.text_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Toggle({ type: ToggleType.Switch, isOn: this.showTranslation })
            .selectedColor(WhaleTheme.ACCENT_PRIMARY)
            .accessibilityText('双语翻译歌词开关')
            .onChange((isOn: boolean) => {
              WhaleStore.get().setShowTranslation(isOn);
            })
        }
        .width('100%')
        .padding(14)
        .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
        .borderRadius(WhaleTheme.RADIUS_MD)
        .accessibilityGroup(true)

        Column({ space: 10 }) {
          Row() {
            Text('歌词快慢调节')
              .fontSize(WhaleTheme.BODY_M)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Blank()
            Text('点中间重置')
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')

          Row({ space: 6 }) {
            Button('慢0.5s')
              .height(40)
              .layoutWeight(1)
              .padding({ left: 4, right: 4 })
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
              .borderRadius(WhaleTheme.RADIUS_SM)
              .accessibilityText('歌词延后 0.5 秒')
              .onClick(() => {
                WhaleStore.get().adjustLyricOffset(-500);
              })
            Button('-0.1s')
              .height(40)
              .layoutWeight(1)
              .padding({ left: 4, right: 4 })
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
              .borderRadius(WhaleTheme.RADIUS_SM)
              .accessibilityText('歌词延后 0.1 秒')
              .onClick(() => {
                WhaleStore.get().adjustLyricOffset(-100);
              })
            Button(this.lyricOffsetLabel())
              .height(40)
              .layoutWeight(1.35)
              .padding({ left: 4, right: 4 })
              .fontSize(WhaleTheme.CAPTION_L)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.lyricOffsetMs === 0 ? $r('app.color.text_primary') : WhaleTheme.ACCENT_PRIMARY)
              .backgroundColor(WhaleTheme.ACCENT_SOFT)
              .borderRadius(WhaleTheme.RADIUS_SM)
              .accessibilityText(`当前同步偏移 ${this.lyricOffsetLabel()}，点击重置`)
              .onClick(() => {
                WhaleStore.get().resetLyricOffset();
                WhaleStore.get().showToast('已重置歌词同步偏移');
              })
            Button('+0.1s')
              .height(40)
              .layoutWeight(1)
              .padding({ left: 4, right: 4 })
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
              .borderRadius(WhaleTheme.RADIUS_SM)
              .accessibilityText('歌词提前 0.1 秒')
              .onClick(() => {
                WhaleStore.get().adjustLyricOffset(100);
              })
            Button('快0.5s')
              .height(40)
              .layoutWeight(1)
              .padding({ left: 4, right: 4 })
              .fontSize(WhaleTheme.CAPTION_L)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
              .borderRadius(WhaleTheme.RADIUS_SM)
              .accessibilityText('歌词提前 0.5 秒')
              .onClick(() => {
                WhaleStore.get().adjustLyricOffset(500);
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
        .borderRadius(WhaleTheme.RADIUS_MD)
      }
      .width('100%')
      .padding({
        left: 20,
        right: 20,
        top: 10,
        bottom: Math.max(22, this.bottomSafeVp + 14)
      })
      .backgroundColor(Color.Transparent)
      .backgroundEffect(
        this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('sheet', this.isDarkMode) : undefined
      )
      .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
      .border({ width: { top: 0.5 }, color: WhaleTheme.CARD_BORDER })
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = Number(newVal.width);
        const h = Number(newVal.height);
        if (w > 0 && Math.abs(w - this.drawerW) > 0.5) {
          this.drawerW = w;
        }
        if (h > 0 && Math.abs(h - this.drawerH) > 0.5) {
          this.drawerH = h;
        }
      })
      .clipShape(
        SmoothCorner.createTopClipShape(
          this.effectiveClipW(),
          this.drawerH > 0 ? this.drawerH : 440,
          WhaleTheme.RADIUS_XL
        )
      )
    }
    .width('100%')
    .constraintSize({ maxWidth: 560 })
    .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('sheet', this.isDarkMode) : undefined)
    .translate({ y: Math.max(0, this.dragY) })
    .transition(WhaleTheme.bottomDrawerTransition())
  }
}

/**
 * 歌曲多功能操作底部抽屉：歌手/专辑跳转、加歌单、下载、音质、定时关闭。
 */
@Component
export struct NowPlayingActionDrawer {
  @Prop currentTrack: Track | null = null;
  @Prop isLocalSource: boolean = false;
  @Prop artworkUrl: string = '';
  @Prop parsedArtists: ResolvedArtistTarget[] = [];
  @Prop customPlaylists: Playlist[] = [];
  @Prop downloadOptions: QualityOption[] = [];
  @Prop qualityOptions: QualityOption[] = [];
  @Prop currentQualityLabel: string = '标准';
  @Prop currentQualityId: string = '128k';
  @Prop downloadSummary: string = '未下载';
  @Prop highestTier: string = '';
  @Prop downloadStates: Record<string, string> = {};
  @Prop sleepTimerMode: SleepTimerMode = 'off';
  @Prop sleepTimerRemainSec: number = 0;
  @Prop sleepTimerSelectedMin: number = 0;
  @Prop sleepTimerFinishTrack: boolean = false;
  @Link actionSubPage: ActionDrawerSubPage;
  @Prop isDarkMode: boolean = false;
  @Prop materialRev: number = 0;
  @Prop bottomSafeVp: number = 24;
  @Prop hostW: number = 390;
  @Prop hostH: number = 844;
  onClose?: () => void;
  onOpenArtist?: (name?: string, id?: string) => void;
  onOpenAlbum?: () => void;
  onDownloadQuality?: (tier: string, label: string) => void;

  @State private dragY: number = 0;
  @State private drawerW: number = 390;
  @State private drawerH: number = 0;
  @State private customSleepMinText: string = '';

  private effectiveClipW(): number {
    if (this.drawerW > 0) {
      return this.drawerW;
    }
    return Math.min(560, this.hostW > 0 ? this.hostW : 390);
  }

  private navigateSubPage(target: ActionDrawerSubPage): void {
    if (this.actionSubPage === target) {
      return;
    }
    this.getUIContext().animateTo({ curve: curves.springMotion(0.36, 1.0) }, () => {
      this.actionSubPage = target;
    });
  }

  private subTitle(): string {
    switch (this.actionSubPage) {
      case 'artist':
        return '选择歌手';
      case 'playlist':
        return '添加到歌单';
      case 'download':
        return '选择下载音质';
      case 'quality':
        return '音质';
      case 'sleepTimer':
        return '定时关闭';
      default:
        return '';
    }
  }

  private formatRemainMMSS(totalSec: number): string {
    const clamped = Math.max(0, Math.floor(totalSec));
    const min = Math.floor(clamped / 60);
    const sec = clamped % 60;
    return `${min < 10 ? '0' + min : String(min)}:${sec < 10 ? '0' + sec : String(sec)}`;
  }

  private sleepTimerSummary(): string {
    if (this.sleepTimerMode === 'waiting_track_end') {
      return '播完当前歌曲后关闭';
    }
    if (this.sleepTimerMode === 'countdown') {
      return `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)}`;
    }
    return '未开启';
  }

  private isCustomSleepActive(): boolean {
    if (this.sleepTimerMode === 'off') {
      return false;
    }
    return this.sleepTimerSelectedMin !== 15
      && this.sleepTimerSelectedMin !== 30
      && this.sleepTimerSelectedMin !== 45
      && this.sleepTimerSelectedMin !== 60;
  }

  private applyCustomSleepTimer(): void {
    const parsed = Number.parseInt(this.customSleepMinText.trim(), 10);
    if (Number.isNaN(parsed) || parsed <= 0) {
      WhaleStore.get().showToast('请输入大于 0 的分钟数', 'info');
      return;
    }
    WhaleStore.get().setSleepTimerMinutes(Math.min(1440, parsed));
    this.customSleepMinText = '';
  }

  private downloadQualityRank(tier: string): number {
    switch (tier) {
      case 'super':
        return 3;
      case 'high':
        return 2;
      case 'standard':
        return 1;
      case 'low':
      default:
        return 0;
    }
  }

  private stateForTier(tier: string): string {
    return this.downloadStates[tier] ?? 'none';
  }

  @Builder
  MenuRow(
    icon: Resource,
    title: string,
    trailing: string,
    enabled: boolean,
    highlightTrailing: boolean,
    onTap: () => void
  ) {
    Button({ type: ButtonType.Normal, stateEffect: enabled }) {
      Row({ space: 12 }) {
        Row() {
          SymbolGlyph(icon)
            .fontSize(20)
            .fontColor([enabled ? $r('app.color.text_primary') : $r('app.color.text_muted')])
        }
        .width(34)
        .height(34)
        .borderRadius(10)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
        .accessibilityLevel('no')

        Text(title)
          .fontSize(WhaleTheme.BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(enabled ? $r('app.color.text_primary') : $r('app.color.text_muted'))
          .layoutWeight(1)
          .maxLines(1)

        if (trailing.length > 0) {
          Text(trailing)
            .fontSize(WhaleTheme.BODY_S)
            .fontWeight(highlightTrailing ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(highlightTrailing ? WhaleTheme.ACCENT_PRIMARY : $r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 140 })
        }

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([$r('app.color.text_muted')])
          .accessibilityLevel('no')
      }
      .width('100%')
      .height(54)
      .padding({ left: 14, right: 14 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor(Color.Transparent)
    .enabled(enabled)
    .accessibilityGroup(true)
    .accessibilityText(trailing.length > 0 ? `${title}，${trailing}` : title)
    .onClick(() => {
      onTap();
    })
  }

  build() {
    Column() {
      Column({ space: 12 }) {
        Column({ space: 10 }) {
          Column()
            .width(36)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.isDarkMode ? '#40FFFFFF' : '#33111827')
            .alignSelf(ItemAlign.Center)

          Stack({ alignContent: Alignment.Center }) {
            if (this.actionSubPage === 'root') {
              Row({ space: 12 }) {
                G2Artwork({
                  imageUrl: this.artworkUrl,
                  fixedSize: 44,
                  radius: 10,
                  placeholderIcon: $r('sys.symbol.music_fill'),
                  iconSize: 20,
                  withShadow: false,
                  placeholderBg: this.isDarkMode ? '#1FFFFFFF' : '#12111827',
                  placeholderTint: $r('app.color.text_muted')
                })

                Column({ space: 2 }) {
                  Text(this.currentTrack?.title ?? '暂无播放曲目')
                    .fontSize(WhaleTheme.BODY_L)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(
                    this.currentTrack !== null
                      ? ((this.currentTrack.album ?? '').trim().length > 0
                        ? `${this.currentTrack.artist} · ${this.currentTrack.album!.trim()}`
                        : this.currentTrack.artist)
                      : '选择歌曲后可查看更多操作'
                  )
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.xmark'))
                    .fontSize(15)
                    .fontColor([$r('app.color.text_primary')])
                }
                .width(34)
                .height(34)
                .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
                .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
                .accessibilityText('关闭菜单')
                .onClick(() => {
                  if (this.onClose !== undefined) {
                    this.onClose();
                  }
                })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .transition(
                TransitionEffect.OPACITY
                  .combine(TransitionEffect.translate({ x: -18 }))
                  .animation({ curve: curves.springMotion(0.36, 1.0) })
              )
            } else {
              Row({ space: 10 }) {
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.chevron_backward'))
                    .fontSize(17)
                    .fontColor([$r('app.color.text_primary')])
                }
                .width(34)
                .height(34)
                .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
                .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
                .accessibilityText('返回菜单')
                .onClick(() => {
                  this.navigateSubPage('root');
                })

                Text(this.subTitle())
                  .fontSize(WhaleTheme.SUBTITLE_L)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)

                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.xmark'))
                    .fontSize(15)
                    .fontColor([$r('app.color.text_primary')])
                }
                .width(34)
                .height(34)
                .responseRegion({ x: -5, y: -5, width: 44, height: 44 })
                .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
                .accessibilityText('关闭菜单')
                .onClick(() => {
                  if (this.onClose !== undefined) {
                    this.onClose();
                  }
                })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .transition(
                TransitionEffect.OPACITY
                  .combine(TransitionEffect.translate({ x: 24 }))
                  .animation({ curve: curves.springMotion(0.36, 1.0) })
              )
            }
          }
          .width('100%')
          .clip(true)
        }
        .width('100%')
        .gesture(
          PanGesture({ direction: PanDirection.Down, distance: 6 })
            .onActionUpdate((event: GestureEvent) => {
              this.dragY = Math.max(0, event.offsetY);
            })
            .onActionEnd((event: GestureEvent) => {
              if (this.dragY > 84 || event.velocityY > 560) {
                if (this.onClose !== undefined) {
                  this.onClose();
                }
              } else {
                this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_GESTURE }, () => {
                  this.dragY = 0;
                });
              }
            })
        )

        Column() {
          if (this.actionSubPage === 'root') {
            Column() {
              this.MenuRow(
                $r('sys.symbol.person'),
                '歌手信息',
                this.currentTrack !== null ? this.currentTrack.artist : '',
                this.currentTrack !== null,
                false,
                () => {
                  if (this.parsedArtists.length > 1) {
                    this.navigateSubPage('artist');
                  } else if (this.onOpenArtist !== undefined) {
                    this.onOpenArtist(undefined, undefined);
                  }
                }
              )

              Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 60, right: 14 })

              this.MenuRow(
                $r('sys.symbol.opticaldisc'),
                '专辑信息',
                (this.currentTrack?.album ?? '').trim().length > 0 ? this.currentTrack!.album!.trim() : '暂无专辑',
                this.currentTrack !== null && (this.currentTrack.album ?? '').trim().length > 0,
                false,
                () => {
                  if (this.onOpenAlbum !== undefined) {
                    this.onOpenAlbum();
                  }
                }
              )

              Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 60, right: 14 })

              this.MenuRow(
                $r('sys.symbol.plus_square'),
                '添加到歌单',
                this.customPlaylists.length > 0 ? `${this.customPlaylists.length} 个歌单` : '暂无歌单',
                this.currentTrack !== null,
                false,
                () => {
                  this.navigateSubPage('playlist');
                }
              )

              Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 60, right: 14 })

              this.MenuRow(
                $r('sys.symbol.arrow_down_circle'),
                '下载',
                this.downloadSummary,
                this.currentTrack !== null,
                this.highestTier.length > 0,
                () => {
                  this.navigateSubPage('download');
                }
              )

              Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 60, right: 14 })

              this.MenuRow(
                $r('sys.symbol.waveform_circle'),
                '音质',
                this.currentQualityLabel,
                this.currentTrack !== null && !this.isLocalSource,
                true,
                () => {
                  this.navigateSubPage('quality');
                }
              )

              Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 60, right: 14 })

              this.MenuRow(
                $r('sys.symbol.clock'),
                '定时关闭',
                this.sleepTimerSummary(),
                true,
                this.sleepTimerMode !== 'off',
                () => {
                  this.navigateSubPage('sleepTimer');
                }
              )
            }
            .width('100%')
            .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
            .borderRadius(WhaleTheme.RADIUS_MD)
            .clip(true)
            .transition(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ x: -34 }))
                .animation({ curve: curves.springMotion(0.36, 1.0) })
            )
          } else if (this.actionSubPage === 'artist') {
            Column() {
              ForEach(this.parsedArtists, (target: ResolvedArtistTarget, idx: number) => {
                Column() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 12 }) {
                      SymbolGlyph($r('sys.symbol.person'))
                        .fontSize(18)
                        .fontColor([$r('app.color.text_primary')])
                      Text(target.name)
                        .fontSize(WhaleTheme.BODY_L)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.text_primary'))
                        .layoutWeight(1)
                        .maxLines(1)
                      SymbolGlyph($r('sys.symbol.chevron_right'))
                        .fontSize(14)
                        .fontColor([$r('app.color.text_muted')])
                    }
                    .width('100%')
                    .height(52)
                    .padding({ left: 16, right: 16 })
                  }
                  .width('100%')
                  .backgroundColor(Color.Transparent)
                  .accessibilityText(`查看歌手 ${target.name}`)
                  .onClick(() => {
                    if (this.onOpenArtist !== undefined) {
                      this.onOpenArtist(target.name, target.id);
                    }
                  })

                  if (idx < this.parsedArtists.length - 1) {
                    Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 16, right: 16 })
                  }
                }
              }, (target: ResolvedArtistTarget, idx: number) => `${target.name}_${idx}`)
            }
            .width('100%')
            .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
            .borderRadius(WhaleTheme.RADIUS_MD)
            .clip(true)
            .transition(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ x: 46 }))
                .animation({ curve: curves.springMotion(0.36, 1.0) })
            )
          } else if (this.actionSubPage === 'playlist') {
            Column() {
              if (this.customPlaylists.length === 0) {
                Column({ space: 6 }) {
                  Text('暂无自定义歌单')
                    .fontSize(WhaleTheme.BODY_L)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                  Text('请先在「我的」页新建歌单后再收藏曲目')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor($r('app.color.text_secondary'))
                }
                .width('100%')
                .padding(24)
                .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                .borderRadius(WhaleTheme.RADIUS_MD)
              } else {
                List() {
                  ForEach(this.customPlaylists, (pl: Playlist, idx: number) => {
                    ListItem() {
                      Column() {
                        Button({ type: ButtonType.Normal, stateEffect: true }) {
                          Row({ space: 12 }) {
                            SymbolGlyph($r('sys.symbol.music_note_list'))
                              .fontSize(18)
                              .fontColor([WhaleTheme.ACCENT_PRIMARY])
                            Text(pl.name)
                              .fontSize(WhaleTheme.BODY_L)
                              .fontWeight(FontWeight.Medium)
                              .fontColor($r('app.color.text_primary'))
                              .layoutWeight(1)
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                            Text(`${pl.track_count} 首`)
                              .fontSize(WhaleTheme.BODY_S)
                              .fontColor($r('app.color.text_secondary'))
                          }
                          .width('100%')
                          .height(52)
                          .padding({ left: 16, right: 16 })
                        }
                        .width('100%')
                        .backgroundColor(Color.Transparent)
                        .accessibilityText(`添加到歌单 ${pl.name}`)
                        .onClick(async () => {
                          if (this.currentTrack !== null) {
                            try {
                              await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.currentTrack]);
                              WhaleStore.get().refreshPlaylists();
                              WhaleStore.get().showSuccess(`已添加到歌单「${pl.name}」`);
                            } catch (err) {
                              WhaleStore.get().showError(`添加失败：${String(err)}`);
                            }
                          }
                          if (this.onClose !== undefined) {
                            this.onClose();
                          }
                        })

                        if (idx < this.customPlaylists.length - 1) {
                          Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 16, right: 16 })
                        }
                      }
                    }
                  }, (pl: Playlist) => pl.id)
                }
                .width('100%')
                .constraintSize({ maxHeight: 280 })
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring)
                .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                .borderRadius(WhaleTheme.RADIUS_MD)
              }
            }
            .width('100%')
            .transition(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ x: 46 }))
                .animation({ curve: curves.springMotion(0.36, 1.0) })
            )
          } else if (this.actionSubPage === 'download') {
            Column() {
              ForEach(this.downloadOptions, (opt: QualityOption, idx: number) => {
                Column() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 10 }) {
                      Text(opt.label)
                        .fontSize(WhaleTheme.BODY_L)
                        .fontWeight(this.stateForTier(opt.tier) === 'completed' ? FontWeight.Bold : FontWeight.Medium)
                        .fontColor(this.stateForTier(opt.tier) === 'completed' ? WhaleTheme.ACCENT_PRIMARY : $r('app.color.text_primary'))
                        .layoutWeight(1)

                      if (this.stateForTier(opt.tier) === 'completed') {
                        Row({ space: 6 }) {
                          Text('已下载')
                            .fontSize(WhaleTheme.BODY_S)
                            .fontWeight(FontWeight.Medium)
                            .fontColor(WhaleTheme.ACCENT_PRIMARY)
                          SymbolGlyph($r('sys.symbol.checkmark'))
                            .fontSize(16)
                            .fontColor([WhaleTheme.ACCENT_PRIMARY])
                        }
                        .alignItems(VerticalAlign.Center)
                      } else if (this.stateForTier(opt.tier) === 'active') {
                        Text('下载中')
                          .fontSize(WhaleTheme.BODY_S)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(WhaleTheme.ACCENT_PRIMARY)
                      } else {
                        Row({ space: 6 }) {
                          if (
                            this.highestTier.length > 0
                            && this.downloadQualityRank(opt.tier) > this.downloadQualityRank(this.highestTier)
                          ) {
                            Text('升级')
                              .fontSize(WhaleTheme.CAPTION_L)
                              .fontWeight(FontWeight.Medium)
                              .fontColor(WhaleTheme.ACCENT_PRIMARY)
                          }
                          SymbolGlyph($r('sys.symbol.arrow_down_circle'))
                            .fontSize(18)
                            .fontColor([WhaleTheme.ACCENT_PRIMARY])
                        }
                        .alignItems(VerticalAlign.Center)
                      }
                    }
                    .width('100%')
                    .height(52)
                    .padding({ left: 16, right: 16 })
                  }
                  .width('100%')
                  .backgroundColor(Color.Transparent)
                  .accessibilityText(`下载 ${opt.label}`)
                  .onClick(() => {
                    const st = this.stateForTier(opt.tier);
                    if (this.onDownloadQuality !== undefined) {
                      this.onDownloadQuality(opt.tier, opt.label);
                    }
                    if (st === 'none' && this.onClose !== undefined) {
                      this.onClose();
                    }
                  })

                  if (idx < this.downloadOptions.length - 1) {
                    Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 16, right: 16 })
                  }
                }
              }, (opt: QualityOption) => `act_dl_${opt.id}`)
            }
            .width('100%')
            .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
            .borderRadius(WhaleTheme.RADIUS_MD)
            .clip(true)
            .transition(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ x: 46 }))
                .animation({ curve: curves.springMotion(0.36, 1.0) })
            )
          } else if (this.actionSubPage === 'quality') {
            List() {
              ForEach(this.qualityOptions, (opt: QualityOption, idx: number) => {
                ListItem() {
                  Column() {
                    Button({ type: ButtonType.Normal, stateEffect: true }) {
                      Row({ space: 12 }) {
                        Text(opt.label)
                          .fontSize(WhaleTheme.BODY_L)
                          .fontWeight(opt.id === this.currentQualityId ? FontWeight.Bold : FontWeight.Medium)
                          .fontColor(opt.id === this.currentQualityId ? WhaleTheme.ACCENT_PRIMARY : $r('app.color.text_primary'))
                          .layoutWeight(1)
                        if (opt.id === this.currentQualityId) {
                          SymbolGlyph($r('sys.symbol.checkmark'))
                            .fontSize(17)
                            .fontColor([WhaleTheme.ACCENT_PRIMARY])
                        }
                      }
                      .width('100%')
                      .height(52)
                      .padding({ left: 16, right: 16 })
                    }
                    .width('100%')
                    .backgroundColor(Color.Transparent)
                    .accessibilityText(`切换音质 ${opt.label}`)
                    .onClick(() => {
                      if (this.onClose !== undefined) {
                        this.onClose();
                      }
                      WhaleStore.get().switchQuality(opt.id, opt.label);
                    })

                    if (idx < this.qualityOptions.length - 1) {
                      Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 16, right: 16 })
                    }
                  }
                }
              }, (opt: QualityOption) => `act_q_${opt.id}`)
            }
            .width('100%')
            .constraintSize({ maxHeight: 300 })
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
            .borderRadius(WhaleTheme.RADIUS_MD)
            .transition(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ x: 46 }))
                .animation({ curve: curves.springMotion(0.36, 1.0) })
            )
          } else if (this.actionSubPage === 'sleepTimer') {
            Scroll() {
              Column({ space: 10 }) {
                if (this.sleepTimerMode !== 'off') {
                  Row({ space: 8 }) {
                    SymbolGlyph($r('sys.symbol.clock'))
                      .fontSize(16)
                      .fontColor([WhaleTheme.ACCENT_PRIMARY])
                    Text(
                      this.sleepTimerMode === 'waiting_track_end'
                        ? '倒计时已结束，等待当前歌曲播完后关闭应用'
                        : (this.sleepTimerFinishTrack
                          ? `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)} · 播完当前歌曲后关闭`
                          : `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)} 后关闭应用`)
                    )
                      .fontSize(WhaleTheme.BODY_S)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(WhaleTheme.ACCENT_PRIMARY)
                      .layoutWeight(1)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .width('100%')
                  .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                  .backgroundColor(WhaleTheme.ACCENT_SOFT)
                  .borderRadius(WhaleTheme.RADIUS_MD)
                }

                Column() {
                  ForEach([0, 15, 30, 45, 60], (preset: number, idx: number) => {
                    Column() {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
                        Row({ space: 10 }) {
                          Text(preset === 0 ? '关闭定时' : `${preset} 分钟后关闭`)
                            .fontSize(WhaleTheme.BODY_L)
                            .fontWeight(
                              (preset === 0 && this.sleepTimerMode === 'off')
                                || (preset > 0 && this.sleepTimerMode !== 'off' && this.sleepTimerSelectedMin === preset)
                                ? FontWeight.Bold
                                : FontWeight.Medium
                            )
                            .fontColor(
                              (preset === 0 && this.sleepTimerMode === 'off')
                                || (preset > 0 && this.sleepTimerMode !== 'off' && this.sleepTimerSelectedMin === preset)
                                ? WhaleTheme.ACCENT_PRIMARY
                                : $r('app.color.text_primary')
                            )
                            .layoutWeight(1)

                          if (preset > 0 && this.sleepTimerMode !== 'off' && this.sleepTimerSelectedMin === preset) {
                            Text(
                              this.sleepTimerMode === 'waiting_track_end'
                                ? '等待播完'
                                : `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)}`
                            )
                              .fontSize(WhaleTheme.BODY_S)
                              .fontWeight(FontWeight.Medium)
                              .fontColor(WhaleTheme.ACCENT_PRIMARY)
                          }

                          if (
                            (preset === 0 && this.sleepTimerMode === 'off')
                            || (preset > 0 && this.sleepTimerMode !== 'off' && this.sleepTimerSelectedMin === preset)
                          ) {
                            SymbolGlyph($r('sys.symbol.checkmark'))
                              .fontSize(17)
                              .fontColor([WhaleTheme.ACCENT_PRIMARY])
                          }
                        }
                        .width('100%')
                        .height(48)
                        .padding({ left: 16, right: 16 })
                      }
                      .width('100%')
                      .backgroundColor(Color.Transparent)
                      .accessibilityText(preset === 0 ? '关闭定时' : `${preset} 分钟后关闭`)
                      .onClick(() => {
                        if (preset === 0) {
                          WhaleStore.get().cancelSleepTimer();
                        } else {
                          WhaleStore.get().setSleepTimerMinutes(preset);
                        }
                      })

                      if (idx < 4) {
                        Divider().color(WhaleTheme.DIVIDER).strokeWidth(0.5).margin({ left: 16, right: 16 })
                      }
                    }
                  }, (preset: number) => `sleep_${preset}`)
                }
                .width('100%')
                .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                .borderRadius(WhaleTheme.RADIUS_MD)
                .clip(true)

                Row({ space: 12 }) {
                  Column({ space: 2 }) {
                    Text('播完当前歌曲后关闭')
                      .fontSize(WhaleTheme.BODY_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                    Text('定时结束时若正在播歌，播完当前歌曲后再关闭应用')
                      .fontSize(WhaleTheme.CAPTION_L)
                      .fontColor($r('app.color.text_secondary'))
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Toggle({ type: ToggleType.Switch, isOn: this.sleepTimerFinishTrack })
                    .selectedColor(WhaleTheme.ACCENT_PRIMARY)
                    .accessibilityText('播完当前歌曲后关闭')
                    .onChange((isOn: boolean) => {
                      WhaleStore.get().setSleepTimerFinishTrack(isOn);
                    })
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 12, bottom: 12 })
                .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                .borderRadius(WhaleTheme.RADIUS_MD)
                .alignItems(VerticalAlign.Center)
                .accessibilityGroup(true)

                Row({ space: 10 }) {
                  Column({ space: 2 }) {
                    Text('自定义')
                      .fontSize(WhaleTheme.BODY_L)
                      .fontWeight(this.isCustomSleepActive() ? FontWeight.Bold : FontWeight.Medium)
                      .fontColor(this.isCustomSleepActive() ? WhaleTheme.ACCENT_PRIMARY : $r('app.color.text_primary'))
                    if (this.isCustomSleepActive()) {
                      Text(
                        this.sleepTimerMode === 'waiting_track_end'
                          ? `${this.sleepTimerSelectedMin} 分钟 · 等待播完`
                          : `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)}`
                      )
                        .fontSize(WhaleTheme.CAPTION_L)
                        .fontColor(WhaleTheme.ACCENT_PRIMARY)
                    } else {
                      Text('输入时间后按回车立即生效')
                        .fontSize(WhaleTheme.CAPTION_L)
                        .fontColor($r('app.color.text_secondary'))
                    }
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Row({ space: 6 }) {
                    TextInput({ placeholder: '时长', text: this.customSleepMinText })
                      .width(78)
                      .height(36)
                      .type(InputType.Number)
                      .enterKeyType(EnterKeyType.Done)
                      .textAlign(TextAlign.End)
                      .fontSize(WhaleTheme.BODY_M)
                      .fontColor($r('app.color.text_primary'))
                      .placeholderColor($r('app.color.text_muted'))
                      .backgroundColor(this.isDarkMode ? '#1FFFFFFF' : '#12111827')
                      .borderRadius(WhaleTheme.RADIUS_SM)
                      .padding({ left: 10, right: 10 })
                      .accessibilityText('自定义定时关闭分钟数')
                      .onChange((val: string) => {
                        this.customSleepMinText = val.replace(/[^0-9]/g, '').slice(0, 4);
                      })
                      .onSubmit(() => {
                        this.applyCustomSleepTimer();
                      })

                    Text('分钟')
                      .fontSize(WhaleTheme.BODY_M)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_secondary'))
                  }
                  .alignItems(VerticalAlign.Center)
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 10, bottom: 10 })
                .backgroundColor(WhaleTheme.SURFACE_SHEET_CARD)
                .borderRadius(WhaleTheme.RADIUS_MD)
                .alignItems(VerticalAlign.Center)
              }
              .width('100%')
            }
            .width('100%')
            .constraintSize({ maxHeight: Math.min(440, (this.hostH > 0 ? this.hostH : 844) * 0.62) })
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .transition(
              TransitionEffect.OPACITY
                .combine(TransitionEffect.translate({ x: 46 }))
                .animation({ curve: curves.springMotion(0.36, 1.0) })
            )
          }
        }
        .width('100%')
        .clip(true)
      }
      .width('100%')
      .padding({
        left: 20,
        right: 20,
        top: 10,
        bottom: Math.max(22, this.bottomSafeVp + 14)
      })
      .backgroundColor(Color.Transparent)
      .backgroundEffect(
        this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('sheet', this.isDarkMode) : undefined
      )
      .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
      .border({ width: { top: 0.5 }, color: WhaleTheme.CARD_BORDER })
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = Number(newVal.width);
        const h = Number(newVal.height);
        if (w > 0 && Math.abs(w - this.drawerW) > 0.5) {
          this.drawerW = w;
        }
        if (h > 0 && Math.abs(h - this.drawerH) > 0.5) {
          this.drawerH = h;
        }
      })
      .clipShape(
        SmoothCorner.createTopClipShape(
          this.effectiveClipW(),
          this.drawerH > 0 ? this.drawerH : 440,
          WhaleTheme.RADIUS_XL
        )
      )
    }
    .width('100%')
    .constraintSize({ maxWidth: 560 })
    .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('sheet', this.isDarkMode) : undefined)
    .translate({ y: Math.max(0, this.dragY) })
    .transition(WhaleTheme.bottomDrawerTransition())
  }
}
