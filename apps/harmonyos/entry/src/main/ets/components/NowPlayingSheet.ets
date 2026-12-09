import {
  curves,
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import {
  AlbumItem,
  AppSettings,
  ArtistItem,
  AudioQuality,
  DownloadTask,
  LyricLine,
  PlayableSource,
  Playlist,
  PluginMeta,
  QualityOption,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { QualityIconVisual, WhaleTheme } from '../theme/WhaleTheme';
import { SmoothCorner } from '../theme/SmoothCorner';
import { AppBreakpoint } from '../entryability/EntryAbility';
import {
  defaultAppSettings,
  LOOP_LIST,
  LOOP_SEQUENCE,
  LOOP_SHUFFLE,
  LOOP_SINGLE,
  SleepTimerMode,
  WhaleStore
} from '../state/WhaleStore';
import { isBuiltinPlatformId, PlatformLogo } from './PlatformLogo';
import { G2Artwork } from './G2Container';
import { TrackRow } from './TrackRow';
import { SheetNavParam } from './SheetDetailView';

type ActionDrawerSubPage = 'root' | 'artist' | 'playlist' | 'download' | 'quality' | 'sleepTimer';

interface TrackExtraArtist {
  name?: string;
  id?: string | number;
  mid?: string;
}

interface TrackExtraPayload {
  id?: string | number;
  artistId?: string | number;
  singerId?: string | number;
  singerid?: string | number;
  singerMid?: string;
  singerMID?: string;
  albumId?: string | number;
  albumMid?: string;
  albumMID?: string;
  artists?: TrackExtraArtist[];
}

interface ResolvedArtistTarget {
  name: string;
  id: string;
}

/**
 * HarmonyOS 7 华为音乐式一镜到底全屏播放页：
 * - 展开/收起：以底部 Dock 播控区域（`wm_dockPlayX/Y/W/H`）为精确起点与终点，
 *   整页画布（含封面、歌名、内联歌词、进度条与控制栏）随外框容器等比居中缩放并连续淡入淡出，形成流畅漏斗吸入动效；
 * - 封面主页 ↔ 歌词页（`sm`）：单一水平进度 `pageP`（0 → 1）实时驱动顶栏双点指示器拉伸、
 *   大封面缩小锚定至歌词页左上角 `46vp` 迷你封面、内联歌词淡出，以及底部主播控自然下沉释放歌词空间；
 * - 封面页信息层级：歌名与进度条之间展示 1–2 行实时同步歌词，底部 5 键播控与 3 枚纯图标拉开舒适间距并整体上移；
 * - 歌词页右下角合并为单一「词」按钮（`lyrics_square`），点击呼出歌词设置底部抽屉（大小 / 双语翻译 / 快慢调节）。
 */
@Component
export struct NowPlayingSheet {
  onCollapsed?: () => void;
  onNavigateToSheet?: (param: SheetNavParam) => void;

  @StorageProp('wm_currentTrack') @Watch('onTrackChanged') currentTrack: Track | null = null;
  @StorageProp('wm_currentSource') currentSource: PlayableSource | null = null;
  @StorageProp('wm_isPlaying') isPlaying: boolean = false;
  @StorageProp('wm_isBuffering') isBuffering: boolean = false;
  @StorageProp('wm_positionMs') positionMs: number = 0;
  @StorageProp('wm_durationMs') durationMs: number = 0;
  @StorageProp('wm_loopMode') loopMode: number = LOOP_LIST;
  @StorageProp('wm_sleepTimerMode') sleepTimerMode: SleepTimerMode = 'off';
  @StorageProp('wm_sleepTimerRemainSec') sleepTimerRemainSec: number = 0;
  @StorageProp('wm_sleepTimerSelectedMin') sleepTimerSelectedMin: number = 0;
  @StorageProp('wm_sleepTimerFinishTrack') sleepTimerFinishTrack: boolean = false;
  @StorageProp('wm_downloads') downloads: DownloadTask[] = [];
  @StorageProp('wm_settings') appSettings: AppSettings = defaultAppSettings();
  @StorageProp('wm_materialRev') materialRev: number = 0;
  @StorageProp('wm_playerBackPressTick') @Watch('onPlayerBackPressTick') playerBackPressTick: number = 0;
  @StorageProp('wm_availableQualities') availableQualities: QualityOption[] = [];
  @StorageProp('wm_lyricLines') lyricLines: LyricLine[] = [];
  @StorageProp('wm_activeLyricIdx') @Watch('onActiveLyricChanged') activeLyricIdx: number = -1;
  @StorageProp('wm_lyricOffsetMs') lyricOffsetMs: number = 0;
  @StorageProp('wm_lyricSizeLevel') @Watch('onLyricSizeStoreChanged') lyricSizeLevel: number = 1;
  @StorageProp('wm_showTranslation') showTranslation: boolean = true;
  @StorageProp('wm_favoriteUids') favoriteUids: string[] = [];
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_queue') queue: Track[] = [];
  @StorageProp('wm_queueIndex') queueIndex: number = -1;
  @StorageProp('isDarkMode') @Watch('onDarkModeChanged') isDarkMode: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @StorageProp('windowWidthVp') windowWidthVp: number = 390;
  @StorageProp('windowHeightVp') windowHeightVp: number = 844;
  @StorageProp('wm_dockPlayX') dockPlayX: number = 72;
  @StorageProp('wm_dockPlayY') dockPlayY: number = 744;
  @StorageProp('wm_dockPlayW') dockPlayW: number = 250;
  @StorageProp('wm_dockPlayH') dockPlayH: number = 48;
  @StorageProp('wm_dockCoverX') dockCoverX: number = 74;
  @StorageProp('wm_dockCoverY') dockCoverY: number = 751;
  @StorageProp('wm_dockCoverSize') dockCoverSize: number = 32;
  @StorageLink('wm_showNowPlaying') @Watch('onShowChanged') showNowPlaying: boolean = false;

  /** 容器从播控台原地展开至全屏的连续进度：0 = 播控台胶囊，1 = 全屏 */
  @State private openP: number = 0;
  /** 独立透明度与动态模糊轨道：与几何弹簧解耦，使松手后 RenderService 按真实「前慢后快」曲线提前溶解，避免末尾模糊盖住播控台再突跳 */
  @State private cardOpacity: number = 0;
  @State private cardBlur: number = 0;
  /** 缩小过程中歌曲封面的额外通透系数（1 = 全屏实色，收拢过程适度加大透明度让封面更轻盈通透） */
  @State private coverShrinkOpacity: number = 1;
  /** 封面主页与歌词页切换的连续进度：0 = 封面主页，1 = 歌词页 */
  @State private pageP: number = 0;
  @State private isPageTransitioning: boolean = false;
  @State private isClosedIdle: boolean = true;
  @State private showQueuePanel: boolean = false;
  @State private showLyricDrawer: boolean = false;
  @State private showActionDrawer: boolean = false;
  @State private actionSubPage: ActionDrawerSubPage = 'root';
  @State private customSleepMinText: string = '';
  // 从歌手/专辑详情直返播放页时的轻量水平入场位移（全屏背景保持不透明以防透出「我的」页）
  @State private directRestoreSlideX: number = 0;
  // 实测底部抽屉真实高度用于顶部双角 G2 裁剪，避免写死高度误裁切底边内容
  @State private queueDrawerH: number = 0;
  @State private lyricDrawerH: number = 0;
  @State private actionDrawerH: number = 0;
  // 抽屉顶栏下拉跟手压回位移
  @State private queueDragY: number = 0;
  @State private lyricDragY: number = 0;
  @State private actionDragY: number = 0;
  // 播控按钮交互动效状态（按压弹性缩放 & 符号轻弹触发计数）
  @State private playBtnPressed: boolean = false;
  @State private loopBounceTick: number = 0;
  @State private prevBounceTick: number = 0;
  @State private nextBounceTick: number = 0;
  @State private queueBounceTick: number = 0;
  @State private isSeeking: boolean = false;
  @State private seekDraftMs: number = 0;
  @State private coverLoadFailed: boolean = false;
  @State private hostW: number = 0;
  @State private hostH: number = 0;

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

  private dragStartPageP: number = 0;
  private dragStartOpenP: number = 1;
  private pageAnimSeq: number = 0;
  private openAnimSeq: number = 0;
  private allowHorizontalSwipe: boolean = false;
  private allowVerticalDismiss: boolean = false;
  private syncingSizeSeg: boolean = false;
  private navLookupBusy: boolean = false;
  private lyricScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.syncSizeIndexFromStore();
    this.syncLyricSegmentTheme();
    this.openP = this.showNowPlaying ? 1 : 0;
    this.cardOpacity = this.showNowPlaying ? 1 : 0;
    this.cardBlur = 0;
    this.coverShrinkOpacity = 1;
    this.isClosedIdle = !this.showNowPlaying;
    this.pageP = 0;
    this.isPageTransitioning = false;
    this.showQueuePanel = false;
    this.showLyricDrawer = false;
    this.showActionDrawer = false;
    this.actionSubPage = 'root';
  }

  aboutToDisappear(): void {
    AppStorage.setOrCreate<number>('wm_playerDragP', -1);
  }

  onDarkModeChanged(): void {
    this.syncLyricSegmentTheme();
  }

  /** 根据深浅色模式同步歌词字号分段按钮颜色，确保浅色抽屉下对比度清晰。 */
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

  onTrackChanged(): void {
    this.coverLoadFailed = false;
  }

  onShowChanged(): void {
    if (this.showNowPlaying) {
      this.isClosedIdle = false;
      // 从歌手/专辑详情页返回时跳过 Dock 展开动画，直接满屏复位并按来源恢复操作抽屉
      if (AppStorage.get<boolean>('wm_playerDirectRestore') === true) {
        AppStorage.setOrCreate<boolean>('wm_playerDirectRestore', false);
        const restoreDrawer = AppStorage.get<boolean>('wm_playerRestoreActionDrawer') === true;
        AppStorage.setOrCreate<boolean>('wm_playerRestoreActionDrawer', false);
        this.openAnimSeq++;
        this.openP = 1;
        this.cardOpacity = 1;
        this.cardBlur = 0;
        this.coverShrinkOpacity = 1;
        this.directRestoreSlideX = -24;
        if (restoreDrawer) {
          this.actionDragY = 0;
          this.actionSubPage = 'root';
          this.showActionDrawer = true;
        }
        this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 1.0) }, () => {
          this.directRestoreSlideX = 0;
        });
        return;
      }
      this.directRestoreSlideX = 0;
      this.animateOpenTo(1);
    } else {
      this.showLyricDrawer = false;
      this.showQueuePanel = false;
      this.showActionDrawer = false;
      this.actionSubPage = 'root';
      this.isPageTransitioning = false;
      this.directRestoreSlideX = 0;
      AppStorage.setOrCreate<number>('wm_playerDragP', -1);
      // 从播放页直跳歌手/专辑详情时立即收隐，不叠播收拢至 Dock 的慢速缩放
      if (AppStorage.get<boolean>('wm_playerInstantHide') === true) {
        AppStorage.setOrCreate<boolean>('wm_playerInstantHide', false);
        this.openAnimSeq++;
        this.openP = 0;
        this.cardOpacity = 0;
        this.cardBlur = 0;
        this.coverShrinkOpacity = 1;
        this.isClosedIdle = true;
        return;
      }
      this.animateCloseToDock();
    }
  }

  onPlayerBackPressTick(): void {
    if (this.playerBackPressTick <= 0 || !this.showNowPlaying) {
      return;
    }
    if (this.showActionDrawer) {
      if (this.actionSubPage !== 'root') {
        this.navigateActionSubPage('root');
      } else {
        this.setActionDrawerOpen(false);
      }
      return;
    }
    if (this.showQueuePanel) {
      this.setQueueDrawerOpen(false);
      return;
    }
    if (this.showLyricDrawer) {
      this.setLyricDrawerOpen(false);
      return;
    }
    this.showNowPlaying = false;
  }

  onLyricSizeStoreChanged(): void {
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
    const clamped = Math.max(0, Math.min(3, this.lyricSizeLevel));
    this.lyricSizeIndexes = [clamped];
    this.syncingSizeSeg = false;
  }

  private animateOpenTo(target: number): void {
    const seq = ++this.openAnimSeq;
    // 从播控台展开时给轻微初始柔焦，随后平滑锐化显现
    if (this.openP < 0.05) {
      this.cardOpacity = 0;
      this.cardBlur = 8;
    }
    this.getUIContext().animateTo({ curve: curves.springMotion(0.46, 1.0) }, () => {
      if (this.openAnimSeq === seq) {
        this.openP = target;
      }
    });
    this.getUIContext().animateTo({
      duration: 240,
      curve: curves.cubicBezierCurve(0.16, 1.0, 0.30, 1.0)
    }, () => {
      if (this.openAnimSeq === seq) {
        this.cardOpacity = 1;
        this.cardBlur = 0;
        this.coverShrinkOpacity = 1;
      }
    });
  }

  private animateCloseToDock(): void {
    const seq = ++this.openAnimSeq;
    // 总时长对齐展开动画（response=0.46），微留 1.02 阻尼缓冲使后半段依然舒缓平顺，
    // 卡片溶解与封面通透同步落在 220–380ms 区间自然入槽
    const o = this.clampedOpen();
    const dissolveDuration = Math.max(260, Math.round(380 * Math.pow(Math.max(0.08, o), 0.40)));
    const coverFadeDuration = Math.max(220, Math.round(320 * Math.pow(Math.max(0.08, o), 0.40)));

    this.getUIContext().animateTo({
      curve: curves.springMotion(0.48, 1.02),
      onFinish: () => {
        if (this.openAnimSeq === seq && !this.showNowPlaying) {
          this.isClosedIdle = true;
          this.pageP = 0;
          this.cardBlur = 0;
          this.coverShrinkOpacity = 1;
          if (this.onCollapsed !== undefined) {
            this.onCollapsed();
          }
        }
      }
    }, () => {
      if (this.openAnimSeq === seq) {
        this.openP = 0;
      }
    });

    this.getUIContext().animateTo({
      duration: dissolveDuration,
      curve: curves.cubicBezierCurve(0.52, 0.0, 0.58, 1.0)
    }, () => {
      if (this.openAnimSeq === seq) {
        this.cardOpacity = 0;
        this.cardBlur = 10;
      }
    });

    // 歌曲封面在缩小飞行期间额外适度提高透明度（不透明度柔和降至 0.25，叠乘外层 cardOpacity 顺滑消融）
    this.getUIContext().animateTo({
      duration: coverFadeDuration,
      curve: curves.cubicBezierCurve(0.45, 0.0, 0.55, 1.0)
    }, () => {
      if (this.openAnimSeq === seq) {
        this.coverShrinkOpacity = 0.25;
      }
    });
  }

  onActiveLyricChanged(): void {
    const lyricsVisible = this.breakpoint !== 'sm' || this.pageP >= 0.5;
    if (this.activeLyricIdx >= 0 && lyricsVisible) {
      try {
        this.lyricScroller.scrollToIndex(this.activeLyricIdx, true, ScrollAlign.CENTER);
      } catch (_err) {
        // 切歌瞬间索引尚未对齐时安全忽略
      }
    }
  }

  private switchPage(targetPage: number, gestureVelocityX: number = 0): void {
    const seq = ++this.pageAnimSeq;
    const span = Math.max(200, this.resolvedHostW() * 0.72);
    const remaining = targetPage - this.pageP;
    let normVel = 0;
    if (Math.abs(remaining) > 0.02 && Math.abs(gestureVelocityX) > 1) {
      const rawVelP = -gestureVelocityX / span;
      normVel = Math.max(-3, Math.min(8, rawVelP / remaining));
    }
    this.isPageTransitioning = true;
    // 采用继承松手速度的临界阻尼弹簧（2 * sqrt(228) ≈ 30.2），确保滑手衔接平滑、零过冲回弹
    this.getUIContext().animateTo({
      curve: curves.interpolatingSpring(normVel, 1, 228, 30.2),
      onFinish: () => {
        if (this.pageAnimSeq === seq) {
          this.isPageTransitioning = false;
        }
      }
    }, () => {
      this.pageP = targetPage;
    });
    if (targetPage === 1) {
      this.onActiveLyricChanged();
    }
  }

  // ───────────────────────── 几何与连续动画插值计算 ─────────────────────────

  private readonly BOTTOM_THREE_BAR_H: number = 44;
  private readonly CONTROLS_TO_BOTTOM_BAR_GAP: number = 28;
  private readonly PLAYBACK_CONTROLS_H: number = 128;
  private readonly CONTROLS_LYRICS_SHIFT: number = 56;

  private clampedOpen(): number {
    return Math.max(0, Math.min(1, this.openP));
  }

  private clampedPage(): number {
    return Math.max(0, Math.min(1, this.pageP));
  }

  private headerTop(): number {
    return Math.max(20, this.topSafeVp) + 14;
  }

  private headerBottom(): number {
    return this.headerTop() + 42;
  }

  private resolvedHostW(): number {
    return this.hostW > 0 ? this.hostW : Math.max(320, this.windowWidthVp);
  }

  private resolvedHostH(): number {
    return this.hostH > 0 ? this.hostH : Math.max(560, this.windowHeightVp);
  }

  private morphBoxX(): number {
    return this.dockPlayX * (1 - this.clampedOpen());
  }

  private morphBoxY(): number {
    return this.dockPlayY * (1 - this.clampedOpen());
  }

  private morphBoxW(): number {
    const fullW = this.resolvedHostW();
    return this.dockPlayW + (fullW - this.dockPlayW) * this.clampedOpen();
  }

  private morphBoxH(): number {
    const fullH = this.resolvedHostH();
    return this.dockPlayH + (fullH - this.dockPlayH) * this.clampedOpen();
  }

  private morphBoxRadius(): number {
    // 最小卡片/Dock 胶囊态使用与 MiniPlayerBar 一致的半高圆角（28vp）；
    // 全屏态在手机端维持 28vp（隐入物理屏 R 角并保证全流程圆角不断档），大屏端平滑插值过渡。
    const dockR = this.dockPlayH > 0 ? Math.min(28, this.dockPlayH / 2) : 28;
    const fullR = this.breakpoint === 'sm' ? dockR : 20;
    return dockR + (fullR - dockR) * this.clampedOpen();
  }

  /** 宽度对齐缩放：令内部画布左右始终铺满形变卡片，杜绝左右黑边与文字裁切 */
  private widthScale(): number {
    const minS = Math.max(0.55, Math.min(1, this.dockPlayW / this.resolvedHostW()));
    return minS + (1 - minS) * this.clampedOpen();
  }

  private playerCanvasOpacity(): number {
    return Math.max(0, Math.min(1, (this.clampedOpen() - 0.22) / 0.78));
  }

  private miniPreviewOpacity(): number {
    // 末段由底层真实播控台提前清晰承接，禁用播放页内迷你预览文字避免双层叠影
    return 0;
  }

  /**
   * 跟手下拉阶段的不透明度（前慢后快三次缓入）：
   * - 即使拉到最小卡片态（openP = 0.18）仍保留约 0.72 实体感，绝不在手中提前凭空消失；
   * - 真正溶解交由松手飞入播控台过程顺滑完成。
   */
  private dragOpacityForOpen(openVal: number): number {
    const collapse = Math.max(0, Math.min(1, 1 - openVal));
    return Math.max(0.72, 1 - 0.34 * collapse * collapse * collapse);
  }

  /**
   * 跟手下拉阶段的轻微柔焦（前慢后快三次缓入）：
   * - 接近全屏返回 0 跳过模糊通道；下拉至最小卡片仅轻微柔焦至 4.5vp，保持自然实体观感。
   */
  private dragBlurForOpen(openVal: number): number {
    const collapse = Math.max(0, Math.min(1, 1 - openVal));
    if (collapse <= 0.04) {
      return 0;
    }
    return 5.5 * collapse * collapse * collapse;
  }

  /** 跟手下拉过程中歌曲封面的额外通透度：适度提高透明度（不透明度平滑降至约 0.62），减轻大封面的遮挡厚重感。 */
  private dragCoverOpacityForOpen(openVal: number): number {
    const collapse = Math.max(0, Math.min(1, 1 - openVal));
    return Math.max(0.58, 1 - 0.52 * Math.pow(collapse, 1.8));
  }

  private miniPreviewX(): number {
    const relCoverX = this.sharedCoverX() - this.morphBoxX();
    return relCoverX + this.sharedCoverSize() + 10;
  }

  private miniPreviewY(): number {
    return this.sharedCoverY() - this.morphBoxY();
  }

  private miniPreviewWidth(): number {
    return Math.max(80, this.morphBoxW() - this.miniPreviewX() - 10);
  }

  private miniPreviewHeight(): number {
    return Math.max(36, this.sharedCoverSize());
  }

  private sharedCoverX(): number {
    const o = this.clampedOpen();
    return this.dockCoverX + (this.targetCoverX() - this.dockCoverX) * o;
  }

  private sharedCoverY(): number {
    const o = this.clampedOpen();
    return this.dockCoverY + (this.targetCoverY() - this.dockCoverY) * o;
  }

  private sharedCoverSize(): number {
    const o = this.clampedOpen();
    return this.dockCoverSize + (this.targetCoverSize() - this.dockCoverSize) * o;
  }

  private sharedCoverRadius(): number {
    const o = this.clampedOpen();
    const startR = this.dockCoverSize / 2;
    return startR + (this.targetCoverRadius() - startR) * o;
  }

  private bottomBarPadding(): number {
    return Math.max(18, this.bottomSafeVp) + 26;
  }

  private bottomThreeBarY(): number {
    return this.resolvedHostH() - this.bottomBarPadding() - this.BOTTOM_THREE_BAR_H;
  }

  private controlsCoverY(): number {
    return this.bottomThreeBarY() - this.CONTROLS_TO_BOTTOM_BAR_GAP - this.PLAYBACK_CONTROLS_H;
  }

  private heroCoverSize(): number {
    if (this.breakpoint === 'sm') {
      // 将封面左右边距缩至原实际边距的约 2/5（18vp/侧），放开 300vp 上限呈现大视觉封面
      const availW = this.resolvedHostW() - 36;
      // 预留：封面下间距(14) + 歌名/歌手行(54) + 内联双行歌词区(66) + 与进度条间距(10) = 144vp
      const availH = this.controlsCoverY() - this.headerBottom() - 8 - 144;
      return Math.max(220, Math.min(availW, Math.max(220, availH)));
    }
    return 268;
  }

  private heroCoverX(): number {
    return (this.resolvedHostW() - this.heroCoverSize()) / 2;
  }

  private heroCoverY(): number {
    const blockBelowCover = 14 + 54 + 66 + 10;
    const freeSpace = Math.max(0, this.controlsCoverY() - this.headerBottom() - this.heroCoverSize() - blockBelowCover);
    return this.headerBottom() + 6 + Math.min(16, freeSpace * 0.35);
  }

  private coverMetaY(): number {
    return this.heroCoverY() + this.heroCoverSize() + 14;
  }

  private coverInlineLyricsY(): number {
    return this.coverMetaY() + 54;
  }

  private coverInlineLyricsH(): number {
    return Math.max(40, this.controlsCoverY() - 8 - this.coverInlineLyricsY());
  }

  private miniCoverSize(): number {
    return 46;
  }

  private miniCoverX(): number {
    return 24;
  }

  private miniCoverY(): number {
    return this.headerBottom() + 8;
  }

  private targetCoverX(): number {
    const p = this.clampedPage();
    return this.heroCoverX() + (this.miniCoverX() - this.heroCoverX()) * p;
  }

  private targetCoverY(): number {
    const p = this.clampedPage();
    return this.heroCoverY() + (this.miniCoverY() - this.heroCoverY()) * p;
  }

  private targetCoverSize(): number {
    const p = this.clampedPage();
    const full = this.heroCoverSize();
    return full + (this.miniCoverSize() - full) * p;
  }

  private targetCoverRadius(): number {
    const p = this.clampedPage();
    return WhaleTheme.RADIUS_HERO_COVER + (10 - WhaleTheme.RADIUS_HERO_COVER) * p;
  }

  // ───────────────────────── 媒体信息与排版尺寸 ─────────────────────────

  private normalizedArtworkUrl(): string {
    const trimmed = (this.currentTrack?.artwork_url ?? '').trim();
    if (trimmed.length === 0) {
      return '';
    }
    if (trimmed.startsWith('//')) {
      return `https:${trimmed}`;
    }
    if (trimmed.startsWith('http://')) {
      return `https://${trimmed.substring(7)}`;
    }
    return trimmed;
  }

  private haloColor(): string {
    const seed = `${this.currentTrack?.title ?? 'Whale'}:${this.currentTrack?.artist ?? 'Music'}`;
    return WhaleTheme.deriveHaloColor(seed);
  }

  // ───────────────────────── 播放页深浅色语义色板（自适应封面柔焦流光） ─────────────────────────

  private npTextPrimary(): string {
    return this.isDarkMode ? '#FFFFFF' : '#E6111827';
  }

  private npTextSecondary(): string {
    return this.isDarkMode ? '#B8FFFFFF' : '#9E111827';
  }

  private npTextMuted(): string {
    return this.isDarkMode ? '#7AFFFFFF' : '#66111827';
  }

  private npIconPrimary(): string {
    return this.isDarkMode ? '#E5FFFFFF' : '#D9111827';
  }

  private npIconSoftBg(): string {
    return this.isDarkMode ? '#22FFFFFF' : '#12111827';
  }

  private npIconActiveBg(): string {
    return this.isDarkMode ? '#2B3B9EFF' : '#1F0A66FF';
  }

  private npAccent(): string {
    return this.isDarkMode ? '#3B9EFF' : '#0A66FF';
  }

  private npPlayBtnBg(): string {
    return this.isDarkMode ? '#FFFFFF' : '#111827';
  }

  private npPlayBtnFg(): string {
    return this.isDarkMode ? '#0D1017' : '#FFFFFF';
  }

  private npPlayBtnBorder(): string {
    return this.isDarkMode ? '#4DFFFFFF' : '#1F000000';
  }

  private npSliderTrack(): string {
    return this.isDarkMode ? '#3DFFFFFF' : '#24111827';
  }

  private npDrawerBg(): string {
    return this.isDarkMode ? '#F2161922' : '#F5F6F8FC';
  }

  private npDrawerCardBg(): string {
    return this.isDarkMode ? '#1CFFFFFF' : '#B8FFFFFF';
  }

  private npDrawerBorder(): string {
    return this.isDarkMode ? '#24FFFFFF' : '#14111827';
  }

  /** 将「半模态面板」组件边框配置映射为顶部描边，确保抽屉响应外观主题的材质与光感设置。 */
  private sheetDrawerBorder(): BorderOptions {
    const borderCfg = WhaleTheme.createComponentBorder('sheet', this.isDarkMode);
    const topW: number = typeof borderCfg.width === 'number' ? borderCfg.width : 0.75;
    return {
      width: { top: topW },
      color: borderCfg.color
    };
  }

  private npDrawerHandle(): string {
    return this.isDarkMode ? '#4DFFFFFF' : '#33111827';
  }

  private npDrawerDivider(): string {
    return this.isDarkMode ? '#1AFFFFFF' : '#12111827';
  }

  private formatRemainMMSS(totalSec: number): string {
    const safe = Math.max(0, Math.floor(totalSec));
    const hours = Math.floor(safe / 3600);
    const mins = Math.floor((safe % 3600) / 60);
    const secs = safe % 60;
    const mm = mins < 10 ? `0${mins}` : `${mins}`;
    const ss = secs < 10 ? `0${secs}` : `${secs}`;
    if (hours > 0) {
      return `${hours}:${mm}:${ss}`;
    }
    return `${mins}:${ss}`;
  }

  private sleepTimerSummary(): string {
    if (this.sleepTimerMode === 'waiting_track_end') {
      return '播完当前歌曲关闭';
    }
    if (this.sleepTimerMode === 'countdown' && this.sleepTimerRemainSec > 0) {
      return `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)}`;
    }
    return '未开启';
  }

  private isCustomSleepActive(): boolean {
    if (this.sleepTimerMode === 'off' || this.sleepTimerSelectedMin <= 0) {
      return false;
    }
    return [15, 30, 45, 60].indexOf(this.sleepTimerSelectedMin) === -1;
  }

  private applyCustomSleepTimer(): void {
    const raw = this.customSleepMinText.trim();
    const mins = parseInt(raw, 10);
    if (isNaN(mins) || mins < 1) {
      WhaleStore.get().showToast('请输入至少 1 分钟的定时时长');
      return;
    }
    const clamped = Math.min(1440, mins);
    this.customSleepMinText = String(clamped);
    WhaleStore.get().setSleepTimerMinutes(clamped);
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (_err) {
      // Ignore focus clear failures.
    }
  }

  private isFavorite(): boolean {
    if (this.currentTrack === null) {
      return false;
    }
    return this.favoriteUids.indexOf(this.currentTrack.uid) !== -1;
  }

  private resolvedSourceId(): string {
    return this.currentSource?.resolved_plugin_id ?? this.currentTrack?.plugin_id ?? '';
  }

  private resolvedSourceDisplayName(): string {
    if (this.currentSource?.is_local) {
      return '本地文件直读';
    }
    const sid = this.resolvedSourceId();
    if (sid.length === 0) {
      return '等待解析';
    }
    if (isBuiltinPlatformId(sid)) {
      return '官方直连';
    }
    const found = this.plugins.find((p: PluginMeta) => p.id === sid);
    return found !== undefined ? found.name : sid;
  }

  private loopLabel(): string {
    switch (this.loopMode) {
      case LOOP_SEQUENCE:
        return '顺序播放';
      case LOOP_SINGLE:
        return '单曲循环';
      case LOOP_SHUFFLE:
        return '随机播放';
      default:
        return '列表循环';
    }
  }

  private loopIcon(): Resource {
    switch (this.loopMode) {
      case LOOP_SEQUENCE:
        return $r('sys.symbol.order_play');
      case LOOP_SINGLE:
        return $r('sys.symbol.repeat_1');
      case LOOP_SHUFFLE:
        return $r('sys.symbol.shuffle');
      default:
        return $r('sys.symbol.repeat');
    }
  }

  private lyricOffsetLabel(): string {
    if (this.lyricOffsetMs === 0) {
      return '同步 0.0s';
    }
    const absSec = (Math.abs(this.lyricOffsetMs) / 1000).toFixed(1);
    return this.lyricOffsetMs > 0 ? `快 ${absSec}s` : `慢 ${absSec}s`;
  }

  private lyricNormalFontSize(): number {
    switch (this.lyricSizeLevel) {
      case 0:
        return 15;
      case 2:
        return 20;
      case 3:
        return 23;
      default:
        return 17;
    }
  }

  private lyricActiveFontSize(): number {
    switch (this.lyricSizeLevel) {
      case 0:
        return 19;
      case 2:
        return 25;
      case 3:
        return 28;
      default:
        return 22;
    }
  }

  private lyricTransFontSize(active: boolean): number {
    const base = this.lyricSizeLevel === 0 ? 12 : (this.lyricSizeLevel === 2 ? 15 : (this.lyricSizeLevel === 3 ? 17 : 13.5));
    return active ? base + 1.5 : base;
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

  private inlinePrimaryLyric(): string {
    if (this.lyricLines.length === 0) {
      return '暂无同步歌词';
    }
    const idx = this.activeLyricIdx >= 0 && this.activeLyricIdx < this.lyricLines.length
      ? this.activeLyricIdx
      : 0;
    return this.lyricLines[idx].text;
  }

  private inlineSecondaryLyric(): string {
    if (this.lyricLines.length === 0) {
      return '左滑或轻触查看完整歌词';
    }
    const idx = this.activeLyricIdx >= 0 && this.activeLyricIdx < this.lyricLines.length
      ? this.activeLyricIdx
      : 0;
    const cur = this.lyricLines[idx];
    if (this.showTranslation && cur.translation && cur.translation.trim().length > 0) {
      return cur.translation.trim();
    }
    if (idx + 1 < this.lyricLines.length) {
      return this.lyricLines[idx + 1].text;
    }
    return '';
  }

  private downloadQualityRank(quality: AudioQuality): number {
    switch (quality) {
      case 'standard':
        return 1;
      case 'high':
        return 2;
      case 'super':
        return 3;
      case 'low':
      default:
        return 0;
    }
  }

  /** 查询当前曲目在指定下载档位的本地状态（已完成 / 进行中 / 未下载）。 */
  private downloadStateForTier(tier: AudioQuality): 'completed' | 'active' | 'none' {
    const track = this.currentTrack;
    if (track === null) {
      return 'none';
    }
    let hasActive = false;
    for (let i = 0; i < this.downloads.length; i++) {
      const task = this.downloads[i];
      if (task.track_uid !== track.uid || task.quality !== tier) {
        continue;
      }
      if (task.state === 'completed') {
        return 'completed';
      }
      if (task.state === 'pending' || task.state === 'downloading' || task.state === 'paused') {
        hasActive = true;
      }
    }
    return hasActive ? 'active' : 'none';
  }

  /** 获取当前曲目本地已下载的最高音质档位（若尚未下载则返回 null）。 */
  private highestDownloadedTier(): AudioQuality | null {
    const track = this.currentTrack;
    if (track === null) {
      return null;
    }
    let best: AudioQuality | null = null;
    let bestRank = -1;
    for (let i = 0; i < this.downloads.length; i++) {
      const task = this.downloads[i];
      if (task.track_uid === track.uid && task.state === 'completed') {
        const r = this.downloadQualityRank(task.quality);
        if (r > bestRank) {
          bestRank = r;
          best = task.quality;
        }
      }
    }
    return best;
  }

  private downloadRowSummary(): string {
    const best = this.highestDownloadedTier();
    if (best !== null) {
      return `已下载 · ${WhaleTheme.qualityLabel(best)}`;
    }
    return '选择音质';
  }

  /** 返回当前生效或已配置的明确音质文案（禁止显示「自动匹配」）。 */
  private currentQualityDisplayLabel(): string {
    if (this.currentSource !== null) {
      return WhaleTheme.resolvedQualityBadge(
        this.currentSource.quality_label,
        this.currentSource.quality_id,
        this.currentSource.quality
      );
    }
    return WhaleTheme.qualityLabel(this.appSettings.preferred_quality);
  }

  private async downloadCurrentWithQuality(quality: AudioQuality, label: string): Promise<void> {
    if (this.currentTrack === null) {
      return;
    }
    const existingState = this.downloadStateForTier(quality);
    if (existingState === 'completed') {
      WhaleStore.get().showToast(`当前歌曲已下载「${label}」版本`);
      return;
    }
    if (existingState === 'active') {
      WhaleStore.get().showToast(`「${label}」已在下载队列中`);
      return;
    }
    const bestExisting = this.highestDownloadedTier();
    const isUpgrade = bestExisting !== null
      && this.downloadQualityRank(quality) > this.downloadQualityRank(bestExisting);
    try {
      await WhaleCoreBridge.enqueueDownload([this.currentTrack], quality);
      WhaleStore.get().refreshDownloads();
      if (isUpgrade) {
        WhaleStore.get().showSuccess(`开始升级下载（${label}），完成后自动替换低音质版本`);
      } else {
        WhaleStore.get().showSuccess(`已加入下载队列（${label}）：${this.currentTrack.title}`);
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private displayedQualityOptions(): QualityOption[] {
    if (this.availableQualities.length > 0) {
      return this.availableQualities;
    }
    if (this.currentSource !== null) {
      return [{
        id: this.currentSource.quality_id ?? this.currentSource.quality,
        label: WhaleTheme.resolvedQualityBadge(
          this.currentSource.quality_label,
          this.currentSource.quality_id,
          this.currentSource.quality
        ),
        tier: this.currentSource.quality
      }];
    }
    return [
      { id: 'flac', label: '无损 FLAC', tier: 'super' },
      { id: '320k', label: '极高 320k', tier: 'high' },
      { id: '128k', label: '标准 128k', tier: 'low' }
    ];
  }

  private displayedDownloadOptions(): QualityOption[] {
    // 下载音质严格提供标准 / 高品质 / 极高 / 无损 4 档
    return [
      { id: 'low', label: '标准', tier: 'low' },
      { id: 'standard', label: '高品质', tier: 'standard' },
      { id: 'high', label: '极高', tier: 'high' },
      { id: 'super', label: '无损', tier: 'super' }
    ];
  }

  private isCurrentQualityOption(opt: QualityOption): boolean {
    if (this.currentSource === null) {
      return opt.tier === this.appSettings.preferred_quality;
    }
    if (this.currentSource.quality_id !== undefined && this.currentSource.quality_id.length > 0) {
      return this.currentSource.quality_id === opt.id;
    }
    return this.currentSource.quality === opt.tier;
  }

  @Builder
  DownloadQualityMenu() {
    Menu() {
      ForEach(this.displayedDownloadOptions(), (opt: QualityOption) => {
        MenuItem({
          content: this.downloadStateForTier(opt.tier) === 'completed'
            ? `${opt.label}（已下载）`
            : (this.downloadStateForTier(opt.tier) === 'active' ? `${opt.label}（下载中）` : opt.label)
        })
          .selected(this.downloadStateForTier(opt.tier) === 'completed')
          .selectIcon(true)
          .onClick(() => {
            this.downloadCurrentWithQuality(opt.tier, opt.label);
          })
      }, (opt: QualityOption) => `dl_${opt.id}_${this.downloadStateForTier(opt.tier)}`)
    }
  }

  @Builder
  QualityMenu() {
    Menu() {
      ForEach(this.displayedQualityOptions(), (opt: QualityOption) => {
        MenuItem({ content: opt.label })
          .selected(this.isCurrentQualityOption(opt))
          .selectIcon(true)
          .onClick(() => {
            WhaleStore.get().switchQuality(opt.id, opt.label);
          })
      }, (opt: QualityOption) => `${opt.id}_${this.currentSource?.quality_id ?? ''}`)
    }
  }

  /** 仅允许添加到用户自定义歌单，云端歌单严格只读。 */
  private customPlaylists(): Playlist[] {
    return this.playlists.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private readExtraId(val?: string | number): string {
    if (typeof val === 'string') {
      const s = val.trim();
      return s.length > 0 && s !== '0' ? s : '';
    }
    if (typeof val === 'number' && val > 0) {
      return String(val);
    }
    return '';
  }

  private parseExtraPayload(track: Track): TrackExtraPayload {
    try {
      const parsed = JSON.parse(track.extra_json || '{}') as TrackExtraPayload;
      return parsed !== null && typeof parsed === 'object' ? parsed : {};
    } catch (_err) {
      return {};
    }
  }

  private parsedTrackArtists(): ResolvedArtistTarget[] {
    const track = this.currentTrack;
    if (track === null) {
      return [];
    }
    const extra = this.parseExtraPayload(track);
    const out: ResolvedArtistTarget[] = [];
    if (Array.isArray(extra.artists)) {
      for (let i = 0; i < extra.artists.length; i++) {
        const a = extra.artists[i];
        const name = (a.name ?? '').trim();
        if (name.length > 0) {
          const aid = this.readExtraId(a.mid) || this.readExtraId(a.id);
          out.push({ name: name, id: aid });
        }
      }
    }
    if (out.length > 0) {
      return out;
    }
    const fallbackId = this.readExtraId(extra.singerMid)
      || this.readExtraId(extra.singerMID)
      || this.readExtraId(extra.artistId)
      || this.readExtraId(extra.singerId)
      || this.readExtraId(extra.singerid);
    const parts = track.artist
      .split(/\s*[\/、,]\s*/)
      .map((s: string) => s.trim())
      .filter((s: string) => s.length > 0 && s !== '未知歌手');
    for (let i = 0; i < parts.length; i++) {
      out.push({ name: parts[i], id: i === 0 ? fallbackId : '' });
    }
    return out;
  }

  private navigateToDetail(param: SheetNavParam): void {
    this.showQueuePanel = false;
    this.showLyricDrawer = false;
    this.showActionDrawer = false;
    this.actionSubPage = 'root';
    if (this.onNavigateToSheet !== undefined) {
      // 先推入详情页并以无 Dock 缩放模式收隐播放页，确保进出详情页均不闪现底层「我的」页
      this.onNavigateToSheet({
        pluginId: param.pluginId,
        title: param.title,
        coverUrl: param.coverUrl,
        extraJson: param.extraJson,
        isTopList: param.isTopList,
        detailKind: param.detailKind,
        preloadedSheet: param.preloadedSheet,
        fromNowPlaying: true,
        fromActionDrawer: param.fromActionDrawer === true
      });
    }
    AppStorage.setOrCreate<boolean>('wm_playerInstantHide', true);
    this.showNowPlaying = false;
  }

  private async openArtistPage(
    explicitName?: string,
    explicitId?: string,
    fromActionDrawer: boolean = false
  ): Promise<void> {
    const track = this.currentTrack;
    if (track === null || this.navLookupBusy) {
      return;
    }
    const artists = this.parsedTrackArtists();
    const targetName = (explicitName ?? (artists.length > 0 ? artists[0].name : track.artist)).trim();
    if (targetName.length === 0 || targetName === '未知歌手') {
      return;
    }
    const targetId = (explicitId ?? (artists.length > 0 ? artists[0].id : '')).trim();
    if (isBuiltinPlatformId(track.plugin_id) && targetId.length > 0 && targetId !== '0') {
      const extraJson = JSON.stringify({
        id: targetId,
        artistId: targetId,
        singerId: targetId,
        singerid: targetId,
        singerMid: targetId,
        singerMID: targetId,
        name: targetName,
        singerName: targetName
      });
      this.navigateToDetail({
        pluginId: track.plugin_id,
        title: targetName,
        extraJson: extraJson,
        isTopList: false,
        detailKind: 'artist',
        fromActionDrawer: fromActionDrawer
      });
      return;
    }

    this.navLookupBusy = true;
    try {
      let found: ArtistItem[] = [];
      if (isBuiltinPlatformId(track.plugin_id)) {
        const res = await WhaleCoreBridge.search(track.plugin_id, targetName, 1, 'artist');
        found = res.artists;
      }
      if (found.length === 0) {
        const resAll = await WhaleCoreBridge.searchAll(targetName, 1, 'artist');
        found = resAll.artists;
      }
      if (found.length === 0) {
        WhaleStore.get().showToast(`未找到歌手「${targetName}」`);
        return;
      }
      const lower = targetName.toLowerCase();
      const matched = found.find((a: ArtistItem) => a.name.trim().toLowerCase() === lower) ?? found[0];
      this.navigateToDetail({
        pluginId: matched.plugin_id,
        title: matched.name,
        coverUrl: matched.avatar_url,
        extraJson: matched.extra_json,
        isTopList: false,
        detailKind: 'artist',
        fromActionDrawer: fromActionDrawer
      });
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.navLookupBusy = false;
    }
  }

  private async openAlbumPage(fromActionDrawer: boolean = false): Promise<void> {
    const track = this.currentTrack;
    if (track === null || this.navLookupBusy) {
      return;
    }
    const albumTitle = (track.album ?? '').trim();
    if (albumTitle.length === 0) {
      return;
    }
    const extra = this.parseExtraPayload(track);
    const albumIdOrMid = this.readExtraId(extra.albumMid)
      || this.readExtraId(extra.albumMID)
      || this.readExtraId(extra.albumId);

    // 必须构造专辑专属 extraJson，切勿透传歌曲 extra_json（其中的 id 为歌曲 ID）
    if (isBuiltinPlatformId(track.plugin_id) && albumIdOrMid.length > 0) {
      const extraJson = JSON.stringify({
        id: albumIdOrMid,
        albumId: albumIdOrMid,
        albumid: albumIdOrMid,
        albumID: albumIdOrMid,
        albumMid: albumIdOrMid,
        albumMID: albumIdOrMid,
        albumName: albumTitle,
        title: albumTitle,
        singerName: track.artist,
        artist: track.artist,
        albumPic: track.artwork_url ?? ''
      });
      this.navigateToDetail({
        pluginId: track.plugin_id,
        title: albumTitle,
        coverUrl: track.artwork_url,
        extraJson: extraJson,
        isTopList: false,
        detailKind: 'album',
        fromActionDrawer: fromActionDrawer
      });
      return;
    }

    this.navLookupBusy = true;
    try {
      const artists = this.parsedTrackArtists();
      const keyword = artists.length > 0 ? `${albumTitle} ${artists[0].name}` : albumTitle;
      let found: AlbumItem[] = [];
      if (isBuiltinPlatformId(track.plugin_id)) {
        const res = await WhaleCoreBridge.search(track.plugin_id, keyword, 1, 'album');
        found = res.albums;
      }
      if (found.length === 0) {
        const resAll = await WhaleCoreBridge.searchAll(keyword, 1, 'album');
        found = resAll.albums;
      }
      if (found.length === 0) {
        WhaleStore.get().showToast(`未找到专辑「${albumTitle}」`);
        return;
      }
      const lower = albumTitle.toLowerCase();
      const matched = found.find((a: AlbumItem) => a.title.trim().toLowerCase() === lower) ?? found[0];
      this.navigateToDetail({
        pluginId: matched.plugin_id,
        title: matched.title,
        coverUrl: matched.artwork_url ?? track.artwork_url,
        extraJson: matched.extra_json,
        isTopList: false,
        detailKind: 'album',
        fromActionDrawer: fromActionDrawer
      });
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.navLookupBusy = false;
    }
  }

  @Builder
  ArtistPickerMenu() {
    Menu() {
      ForEach(this.parsedTrackArtists(), (target: ResolvedArtistTarget, idx: number) => {
        MenuItem({ content: target.name })
          .onClick(() => {
            this.openArtistPage(target.name, target.id);
          })
      }, (target: ResolvedArtistTarget, idx: number) => `${target.name}_${idx}`)
    }
  }

  @Builder
  PlaylistAddMenu() {
    Menu() {
      if (this.customPlaylists().length === 0) {
        MenuItem({ content: '暂无自定义歌单（请先在「我的」创建）' })
          .enabled(false)
      } else {
        ForEach(this.customPlaylists(), (pl: Playlist) => {
          MenuItem({ content: pl.name })
            .onClick(async () => {
              if (this.currentTrack !== null) {
                await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.currentTrack]);
                WhaleStore.get().refreshPlaylists();
                WhaleStore.get().showSuccess(`已添加到歌单「${pl.name}」`);
              }
            })
        }, (pl: Playlist) => pl.id)
      }
    }
  }

  // ───────────────────────── 模块视图 Builders ─────────────────────────

  @Builder
  TopHeaderBar() {
    // 顶部栏：左 ∨ 收起 | 中 弹性拉伸双点指示器 | 右 更多菜单（唤出底部操作抽屉）
    Row() {
      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.chevron_down'))
          .fontSize(21)
          .fontColor([this.npIconPrimary()])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .accessibilityText('收起播放页')
      .onClick(() => {
        this.showNowPlaying = false;
      })

      Blank()

      if (this.breakpoint === 'sm') {
        Row({ space: 6 }) {
          Column()
            .width(16 - 11 * this.clampedPage())
            .height(5)
            .borderRadius(3)
            .backgroundColor(this.npTextPrimary())
            .opacity(1 - 0.6 * this.clampedPage())

          Column()
            .width(5 + 11 * this.clampedPage())
            .height(5)
            .borderRadius(3)
            .backgroundColor(this.npTextPrimary())
            .opacity(0.4 + 0.6 * this.clampedPage())
        }
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })
        .accessibilityText('切换封面与歌词')
        .onClick(() => {
          this.switchPage(this.pageP < 0.5 ? 1 : 0);
        })
      } else {
        Text('正在播放')
          .fontSize(WhaleTheme.BODY_M)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.npTextSecondary())
      }

      Blank()

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.dot_grid_1x2_circle'))
          .fontSize(22)
          .fontColor([this.showActionDrawer ? this.npAccent() : this.npIconPrimary()])
      }
      .width(40)
      .height(40)
      .backgroundColor(this.showActionDrawer ? this.npIconActiveBg() : Color.Transparent)
      .accessibilityText('更多操作')
      .onClick(() => {
        this.setActionDrawerOpen(true);
      })
    }
    .width('100%')
    .height(42)
    .padding({ left: 18, right: 18 })
  }

  @Builder
  SharedCoverView() {
    // 使用 GPU 原生可插值的 borderRadius + clip(true) 替代 PathShape clipShape：
    // PathShape 在 animateTo 期间无法逐帧插值，会导致松手瞬跳至 46vp 小封面以及放大回封面页时短暂出现直角。
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.BottomStart }) {
        if (this.normalizedArtworkUrl().length > 0 && !this.coverLoadFailed) {
          Image(this.normalizedArtworkUrl())
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .backgroundColor('#24FFFFFF')
            .borderRadius(this.sharedCoverRadius())
            .onError(() => {
              this.coverLoadFailed = true;
            })
        } else {
          Column() {
            SymbolGlyph($r('sys.symbol.music_fill'))
              .fontSize(this.sharedCoverSize() * 0.36)
              .fontColor(['#D9FFFFFF'])
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#24FFFFFF')
          .borderRadius(this.sharedCoverRadius())
        }

        // 封面左下角低对比音质/音源角标：切入歌词或缩回 Dock 时自然消隐
        if (this.currentTrack !== null && this.breakpoint === 'sm' && this.clampedPage() <= 0.4) {
          Row({ space: 6 }) {
            Text(this.currentQualityDisplayLabel())
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor('#E6FFFFFF')
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
              .backgroundColor('#73000000')
              .borderRadius(6)
              .border({ width: 0.5, color: '#33FFFFFF' })

            if (!this.currentSource?.is_local) {
              Text(this.resolvedSourceDisplayName())
                .fontSize(10)
                .fontWeight(FontWeight.Medium)
                .fontColor('#E6FFFFFF')
                .padding({ left: 7, right: 7, top: 3, bottom: 3 })
                .backgroundColor('#73000000')
                .borderRadius(6)
                .border({ width: 0.5, color: '#33FFFFFF' })
            }
          }
          .padding({ left: 12, bottom: 12 })
          .opacity(Math.max(0, (1 - this.clampedPage() * 2.8) * this.playerCanvasOpacity()))
        }
      }
      .width('100%')
      .height('100%')
      .borderRadius(this.sharedCoverRadius())
      .clip(true)
    }
    .width(this.sharedCoverSize())
    .height(this.sharedCoverSize())
    .borderRadius(this.sharedCoverRadius())
    .shadow({
      radius: 28 * this.clampedOpen() * (1 - 0.65 * this.clampedPage()) * this.coverShrinkOpacity,
      color: '#40000000',
      offsetY: 12 * this.clampedOpen() * (1 - 0.65 * this.clampedPage()) * this.coverShrinkOpacity
    })
    .opacity(Math.max(0, Math.min(1, this.coverShrinkOpacity)))
    .position({
      x: this.sharedCoverX() - this.morphBoxX(),
      y: this.sharedCoverY() - this.morphBoxY()
    })
    .translate({ x: this.directRestoreSlideX })
    .zIndex(12)
    .onClick(() => {
      if (this.breakpoint === 'sm' && this.clampedOpen() > 0.7) {
        if (this.pageP < 0.5) {
          // 封面页点击歌曲封面改为唤出底部多功能操作抽屉
          this.setActionDrawerOpen(true);
        } else {
          // 歌词页左上角迷你封面点击仍返回封面页
          this.switchPage(0);
        }
      }
    })
  }

  @Builder
  MiniMorphPreview() {
    // 当播放页接近收进 Dock 时实时锚定在共享封面右侧与同高位置，确保最小卡片上方并排展示封面、歌名/歌手与播放暂停
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(this.currentTrack?.title ?? 'WhaleMusic')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.npTextPrimary())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.currentTrack?.artist ?? '')
          .fontSize(11)
          .fontColor(this.npTextSecondary())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
        .fontSize(19)
        .fontColor([this.npTextPrimary()])
    }
    .position({ x: this.miniPreviewX(), y: this.miniPreviewY() })
    .width(this.miniPreviewWidth())
    .height(this.miniPreviewHeight())
    .alignItems(VerticalAlign.Center)
    .opacity(this.miniPreviewOpacity())
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  CoverInlineLyricsRow() {
    Column({ space: 6 }) {
      Text(this.inlinePrimaryLyric())
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.lyricLines.length > 0 ? this.npTextPrimary() : this.npTextMuted())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Start)

      if (this.inlineSecondaryLyric().length > 0) {
        Text(this.inlineSecondaryLyric())
          .fontSize(13)
          .fontWeight(FontWeight.Normal)
          .fontColor(this.npTextSecondary())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .textAlign(TextAlign.Start)
      }
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  CoverTrackMetaRow() {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(this.currentTrack?.title ?? '暂无播放曲目')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.npTextPrimary())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: 6 }) {
          if (!this.currentSource?.is_local && this.currentTrack !== null && isBuiltinPlatformId(this.currentTrack.plugin_id)) {
            PlatformLogo({ platformId: this.currentTrack.plugin_id, logoSize: 15 })
          }
          if (this.currentTrack === null) {
            Text('从首页或搜索选择一首歌曲')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.npTextSecondary())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          } else if (this.parsedTrackArtists().length > 1) {
            Text(this.currentTrack.artist)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.npTextPrimary())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({
                maxWidth: (this.currentTrack.album ?? '').trim().length > 0 ? '54%' : '92%'
              })
              .padding({ top: 3, bottom: 3 })
              .accessibilityText(`查看歌手 ${this.currentTrack.artist}`)
              .bindMenu(this.ArtistPickerMenu(), {
                systemMaterial: WhaleTheme.createThickMaterial()
              })
          } else {
            Text(this.currentTrack.artist)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.npTextPrimary())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({
                maxWidth: (this.currentTrack.album ?? '').trim().length > 0 ? '54%' : '92%'
              })
              .padding({ top: 3, bottom: 3 })
              .accessibilityText(`查看歌手 ${this.currentTrack.artist}`)
              .onClick(() => {
                this.openArtistPage();
              })
          }

          if (this.currentTrack !== null && (this.currentTrack.album ?? '').trim().length > 0) {
            Text('·')
              .fontSize(14)
              .fontColor(this.npTextMuted())

            Text(this.currentTrack.album!.trim())
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.npTextSecondary())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
              .padding({ top: 3, bottom: 3 })
              .accessibilityText(`查看专辑 ${this.currentTrack.album!.trim()}`)
              .onClick(() => {
                this.openAlbumPage();
              })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph(this.isFavorite() ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
          .fontSize(23)
          .fontColor([this.isFavorite() ? '#F43F5E' : this.npIconPrimary()])
          .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.isFavorite() ? 1 : 0)
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .accessibilityText(this.isFavorite() ? '取消喜欢' : '喜欢')
      .onClick(() => {
        if (this.currentTrack !== null) {
          WhaleStore.get().toggleFavorite(this.currentTrack);
        }
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  /** 统一打开/收起播放队列抽屉，打开前重置拖拽位移以从底边完整拉起。 */
  private setQueueDrawerOpen(open: boolean): void {
    if (open) {
      this.queueDragY = 0;
    }
    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
      this.showQueuePanel = open;
    });
  }

  /** 统一打开/收起歌词设置抽屉，打开前重置拖拽位移以从底边完整拉起。 */
  private setLyricDrawerOpen(open: boolean): void {
    if (open) {
      this.lyricDragY = 0;
    }
    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
      this.showLyricDrawer = open;
    });
  }

  /** 统一打开/收起歌曲更多操作底部抽屉，每次打开自动回到主菜单并清零拖拽位移。 */
  private setActionDrawerOpen(open: boolean): void {
    if (open) {
      this.actionDragY = 0;
      this.actionSubPage = 'root';
    }
    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
      this.showActionDrawer = open;
    });
  }

  /** 操作抽屉一级菜单 ↔ 二级子页切换，使用临界阻尼弹簧平滑过渡高度与左右滑入滑出。 */
  private navigateActionSubPage(target: ActionDrawerSubPage): void {
    if (this.actionSubPage === target) {
      return;
    }
    this.getUIContext().animateTo({ curve: curves.springMotion(0.36, 1.0) }, () => {
      this.actionSubPage = target;
    });
  }

  private currentQualityVisual(): QualityIconVisual {
    return WhaleTheme.qualityIconVisual(
      this.currentSource?.quality_id,
      this.currentSource?.quality,
      this.currentSource?.is_local === true,
      this.isDarkMode
    );
  }

  private currentQualityA11yLabel(): string {
    if (this.currentSource === null) {
      return '切换音质';
    }
    const label = WhaleTheme.resolvedQualityBadge(
      this.currentSource.quality_label,
      this.currentSource.quality_id,
      this.currentSource.quality
    );
    return `切换音质，当前 ${label}`;
  }

  @Builder
  QualityBadgeIcon() {
    // 不同音质档位使用独立徽章文字与深浅色自适应配色，未解析完成时展示声波占位图标
    if (this.currentSource === null) {
      SymbolGlyph($r('sys.symbol.waveform_circle'))
        .fontSize(22)
        .fontColor([this.npIconPrimary()])
    } else {
      Row() {
        Text(this.currentQualityVisual().badge)
          .fontSize(this.currentQualityVisual().fontSize)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.currentQualityVisual().fgColor)
          .maxLines(1)
      }
      .constraintSize({ minWidth: 30 })
      .height(21)
      .padding({ left: 5.5, right: 5.5 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .backgroundColor(this.currentQualityVisual().bgColor)
      .borderRadius(6)
      .border({ width: 1.35, color: this.currentQualityVisual().borderColor })
    }
  }

  @Builder
  BottomThreeIconBar() {
    // 播放页底部保留 3 个核心快捷操作：分档位音质徽章图标、下载（arrow_down_circle）、加歌单（plus_square）
    Row() {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        this.QualityBadgeIcon()
      }
      .width(48)
      .height(44)
      .borderRadius(22)
      .backgroundColor(Color.Transparent)
      .accessibilityText(this.currentQualityA11yLabel())
      .bindMenu(this.QualityMenu(), {
        systemMaterial: WhaleTheme.createThickMaterial()
      })

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.arrow_down_circle'))
          .fontSize(23)
          .fontColor([this.npIconPrimary()])
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .accessibilityText('下载歌曲')
      .bindMenu(this.DownloadQualityMenu(), {
        systemMaterial: WhaleTheme.createThickMaterial()
      })

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.plus_square'))
          .fontSize(22)
          .fontColor([this.npIconPrimary()])
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .accessibilityText('添加到歌单')
      .bindMenu(this.PlaylistAddMenu(), {
        systemMaterial: WhaleTheme.createThickMaterial()
      })
    }
    .width('100%')
    .padding({ left: 26, right: 26 })
    .justifyContent(FlexAlign.SpaceBetween)
  }

  @Builder
  LyricsScrollArea() {
    if (this.lyricLines.length === 0) {
      Column({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.lyrics_square'))
          .fontSize(40)
          .fontColor([this.npTextMuted()])
        Text('当前歌曲暂无同步歌词')
          .fontSize(WhaleTheme.BODY_M)
          .fontColor(this.npTextSecondary())
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      List({ space: 16, scroller: this.lyricScroller }) {
        ForEach(this.lyricLines, (line: LyricLine, idx: number) => {
          ListItem() {
            Column({ space: 4 }) {
              Text(line.text)
                .fontSize(idx === this.activeLyricIdx ? this.lyricActiveFontSize() : this.lyricNormalFontSize())
                .fontWeight(idx === this.activeLyricIdx ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(idx === this.activeLyricIdx ? this.npTextPrimary() : this.npTextMuted())
                .lineHeight((idx === this.activeLyricIdx ? this.lyricActiveFontSize() : this.lyricNormalFontSize()) * 1.42)
                .textAlign(TextAlign.Start)
                .animation({ curve: WhaleTheme.SPRING_TRANSITION })

              if (this.showTranslation && line.translation && line.translation.length > 0) {
                Text(line.translation)
                  .fontSize(this.lyricTransFontSize(idx === this.activeLyricIdx))
                  .fontColor(idx === this.activeLyricIdx ? this.npTextSecondary() : this.npTextMuted())
                  .textAlign(TextAlign.Start)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 8, right: 8, top: 6, bottom: 6 })
            .borderRadius(WhaleTheme.RADIUS_SM)
            .onClick(() => {
              WhaleStore.get().seekTo(Math.max(0, line.time_ms - this.lyricOffsetMs));
            })
          }
        }, (line: LyricLine, idx: number) => `${line.time_ms}_${idx}_${this.lyricSizeLevel}_${this.showTranslation}_${this.isDarkMode}`)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .contentStartOffset(16)
      .contentEndOffset(36)
    }
  }

  @Builder
  PlaybackControlsSection() {
    Column({ space: 14 }) {
      Column({ space: 2 }) {
        // 保持足够高度（36vp）并固定 trackThickness 与 blockSize，防止拖动过程中因按压态或动态重设属性触发 ArkUI 回退至 4vp 默认细条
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
          .selectedColor(this.npTextPrimary())
          .trackColor(this.npSliderTrack())
          .blockColor(this.npTextPrimary())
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
            .fontColor(this.npTextSecondary())
          Blank()
          Text(WhaleTheme.formatDurationMs(this.durationMs))
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextSecondary())
        }
        .width('100%')
      }
      .width('100%')

      // 优化后的 5 键主播控区：播放顺序（去背景底色、全状态统一图标色） | 上一首 | 光学居中悬浮播放/暂停 | 下一首 | 音乐队列（music_note_list）
      Row() {
        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph(this.loopIcon())
            .fontSize(22)
            .renderingStrategy(SymbolRenderingStrategy.MULTIPLE_OPACITY)
            .fontColor([this.npIconPrimary()])
            .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.loopBounceTick)
        }
        .width(44)
        .height(44)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.loopLabel())
        .onClick(() => {
          this.loopBounceTick++;
          WhaleStore.get().cycleLoopMode();
          WhaleStore.get().showToast(this.loopLabel(), 'info', 1200);
        })

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(30)
            .fontColor([this.npTextPrimary()])
            .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.DOWN), this.prevBounceTick)
        }
        .width(54)
        .height(54)
        .backgroundColor(Color.Transparent)
        .accessibilityText('上一首')
        .onClick(() => {
          this.prevBounceTick++;
          WhaleStore.get().playPrevious();
        })

        Button({ type: ButtonType.Circle, stateEffect: false }) {
          if (this.isBuffering) {
            LoadingProgress().width(30).height(30).color(this.npPlayBtnFg())
          } else {
            // 播放三角图标做 2vp 光学右偏补偿，确保肉眼完全居中于圆形按钮
            SymbolGlyph(this.isPlaying ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
              .fontSize(31)
              .fontColor([this.npPlayBtnFg()])
              .translate({ x: this.isPlaying ? 0 : 2 })
              .symbolEffect(new ReplaceSymbolEffect(EffectScope.WHOLE), true)
          }
        }
        .width(68)
        .height(68)
        .backgroundColor(this.npPlayBtnBg())
        .border({ width: 0.5, color: this.npPlayBtnBorder() })
        .shadow({ radius: 26, color: this.isDarkMode ? '#4D000000' : '#26000000', offsetY: 8 })
        .scale({ x: this.playBtnPressed ? 0.92 : 1, y: this.playBtnPressed ? 0.92 : 1 })
        .animation({ curve: WhaleTheme.SPRING_GESTURE })
        .accessibilityText(this.isPlaying ? '暂停' : '播放')
        .onTouch((event: TouchEvent) => {
          if (event.type === TouchType.Down) {
            this.playBtnPressed = true;
          } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
            this.playBtnPressed = false;
          }
        })
        .onClick(() => {
          WhaleStore.get().togglePlayPause();
        })

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(30)
            .fontColor([this.npTextPrimary()])
            .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.nextBounceTick)
        }
        .width(54)
        .height(54)
        .backgroundColor(Color.Transparent)
        .accessibilityText('下一首')
        .onClick(() => {
          this.nextBounceTick++;
          WhaleStore.get().playNext();
        })

        Button({ type: ButtonType.Circle, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.music_note_list'))
            .fontSize(22)
            .renderingStrategy(SymbolRenderingStrategy.MULTIPLE_OPACITY)
            .fontColor([this.showQueuePanel ? this.npAccent() : this.npIconPrimary()])
            .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.queueBounceTick)
        }
        .width(44)
        .height(44)
        .backgroundColor(this.showQueuePanel ? this.npIconActiveBg() : Color.Transparent)
        .accessibilityText('播放队列')
        .onClick(() => {
          this.queueBounceTick++;
          this.setQueueDrawerOpen(!this.showQueuePanel);
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
  }

  @Builder
  LyricSettingsDrawer() {
    Column({ space: 14 }) {
      // 顶栏手势区支持下拉跟手压回底部收起
      Column({ space: 10 }) {
        Column()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.npDrawerHandle())
          .alignSelf(ItemAlign.Center)

        Row() {
          Text('歌词设置')
            .fontSize(WhaleTheme.SUBTITLE_L)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.npTextPrimary())
          Blank()
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(15)
              .fontColor([this.npTextPrimary()])
          }
          .width(34)
          .height(34)
          .backgroundColor(this.npIconSoftBg())
          .accessibilityText('关闭歌词设置')
          .onClick(() => {
            this.setLyricDrawerOpen(false);
          })
        }
        .width('100%')
      }
      .width('100%')
      .gesture(
        PanGesture({ direction: PanDirection.Down, distance: 6 })
          .onActionUpdate((event: GestureEvent) => {
            this.lyricDragY = Math.max(0, event.offsetY);
          })
          .onActionEnd((event: GestureEvent) => {
            if (this.lyricDragY > 84 || event.velocityY > 560) {
              this.setLyricDrawerOpen(false);
            } else {
              this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_GESTURE }, () => {
                this.lyricDragY = 0;
              });
            }
          })
      )

      // 1. 调节歌词大小
      Column({ space: 10 }) {
        Row() {
          Text('歌词大小')
            .fontSize(WhaleTheme.BODY_M)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.npTextPrimary())
          Blank()
          Text(this.lyricSizeLabel())
            .fontSize(WhaleTheme.BODY_S)
            .fontColor(this.npTextSecondary())
        }
        .width('100%')

        SegmentButton({
          options: this.lyricSizeSegmentOptions,
          selectedIndexes: $lyricSizeIndexes
        })
      }
      .width('100%')
      .padding(14)
      .backgroundColor(this.npDrawerCardBg())
      .borderRadius(WhaleTheme.RADIUS_MD)

      // 2. 开启和关闭双语翻译
      Row() {
        Column({ space: 2 }) {
          Text('双语翻译歌词')
            .fontSize(WhaleTheme.BODY_M)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.npTextPrimary())
          Text('开启后在原词下方显示译文')
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextSecondary())
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: this.showTranslation })
          .selectedColor(this.npAccent())
          .onChange((isOn: boolean) => {
            WhaleStore.get().setShowTranslation(isOn);
          })
      }
      .width('100%')
      .padding(14)
      .backgroundColor(this.npDrawerCardBg())
      .borderRadius(WhaleTheme.RADIUS_MD)

      // 3. 调节歌词快慢
      Column({ space: 10 }) {
        Row() {
          Text('歌词快慢调节')
            .fontSize(WhaleTheme.BODY_M)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.npTextPrimary())
          Blank()
          Text('点中间重置')
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextSecondary())
        }
        .width('100%')

        Row({ space: 6 }) {
          Button('慢0.5s')
            .height(36)
            .layoutWeight(1)
            .padding({ left: 4, right: 4 })
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextPrimary())
            .backgroundColor(this.npIconSoftBg())
            .borderRadius(WhaleTheme.RADIUS_SM)
            .onClick(() => {
              WhaleStore.get().adjustLyricOffset(-500);
            })
          Button('-0.1s')
            .height(36)
            .layoutWeight(1)
            .padding({ left: 4, right: 4 })
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextPrimary())
            .backgroundColor(this.npIconSoftBg())
            .borderRadius(WhaleTheme.RADIUS_SM)
            .onClick(() => {
              WhaleStore.get().adjustLyricOffset(-100);
            })
          Button(this.lyricOffsetLabel())
            .height(36)
            .layoutWeight(1.35)
            .padding({ left: 4, right: 4 })
            .fontSize(WhaleTheme.CAPTION_L)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.lyricOffsetMs === 0 ? this.npTextPrimary() : this.npAccent())
            .backgroundColor(this.npIconActiveBg())
            .borderRadius(WhaleTheme.RADIUS_SM)
            .onClick(() => {
              WhaleStore.get().resetLyricOffset();
              WhaleStore.get().showToast('已重置歌词同步偏移');
            })
          Button('+0.1s')
            .height(36)
            .layoutWeight(1)
            .padding({ left: 4, right: 4 })
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextPrimary())
            .backgroundColor(this.npIconSoftBg())
            .borderRadius(WhaleTheme.RADIUS_SM)
            .onClick(() => {
              WhaleStore.get().adjustLyricOffset(100);
            })
          Button('快0.5s')
            .height(36)
            .layoutWeight(1)
            .padding({ left: 4, right: 4 })
            .fontSize(WhaleTheme.CAPTION_L)
            .fontColor(this.npTextPrimary())
            .backgroundColor(this.npIconSoftBg())
            .borderRadius(WhaleTheme.RADIUS_SM)
            .onClick(() => {
              WhaleStore.get().adjustLyricOffset(500);
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(14)
      .backgroundColor(this.npDrawerCardBg())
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
    .border(
      this.materialRev >= 0 ? this.sheetDrawerBorder() : { width: { top: 0.5 }, color: this.npDrawerBorder() }
    )
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('sheet', this.isDarkMode) : undefined)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const h = Number(newVal.height);
      if (h > 0 && Math.abs(h - this.lyricDrawerH) > 0.5) {
        this.lyricDrawerH = h;
      }
    })
    .clipShape(
      SmoothCorner.createTopClipShape(
        this.resolvedHostW(),
        this.lyricDrawerH > 0 ? this.lyricDrawerH : 440,
        WhaleTheme.RADIUS_XL
      )
    )
    .translate({ y: Math.max(0, this.lyricDragY) })
    .transition(WhaleTheme.bottomDrawerTransition())
  }

  @Builder
  QueueOverlay() {
    Column({ space: 10 }) {
      // 顶栏手势区：与歌词设置抽屉统一的拖拽提示条，并支持向下拖拉跟手压回底部收起
      Column({ space: 10 }) {
        Column()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.npDrawerHandle())
          .alignSelf(ItemAlign.Center)

        Row() {
          Text(`播放队列（${this.queue.length}）`)
            .fontSize(WhaleTheme.SUBTITLE_L)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.npTextPrimary())
          Blank()
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(16)
              .fontColor([this.npTextPrimary()])
          }
          .width(WhaleTheme.TOUCH_MIN)
          .height(WhaleTheme.TOUCH_MIN)
          .backgroundColor(this.npIconSoftBg())
          .accessibilityText('关闭播放队列')
          .onClick(() => {
            this.setQueueDrawerOpen(false);
          })
        }
        .width('100%')
        .padding({ left: 20, right: 20 })
      }
      .width('100%')
      .gesture(
        PanGesture({ direction: PanDirection.Down, distance: 6 })
          .onActionUpdate((event: GestureEvent) => {
            this.queueDragY = Math.max(0, event.offsetY);
          })
          .onActionEnd((event: GestureEvent) => {
            if (this.queueDragY > 84 || event.velocityY > 560) {
              this.setQueueDrawerOpen(false);
            } else {
              this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_GESTURE }, () => {
                this.queueDragY = 0;
              });
            }
          })
      )

      if (this.queue.length === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.music_note_list'))
            .fontSize(36)
            .fontColor([this.npTextMuted()])
          Text('当前播放队列为空')
            .fontSize(WhaleTheme.BODY_M)
            .fontColor(this.npTextSecondary())
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: Math.max(20, this.bottomSafeVp + 10) })
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        // 移除外层底部空白内边距，列表直达屏幕底边并通过 contentEndOffset 保证末曲滚出避让区
        List({ space: 0, initialIndex: Math.max(0, this.queueIndex - 2) }) {
          ForEach(this.queue, (item: Track, index: number) => {
            ListItem() {
              TrackRow({
                track: item,
                isActive: index === this.queueIndex,
                showDivider: index < this.queue.length - 1,
                darkSurface: this.isDarkMode,
                onPlay: () => {
                  WhaleStore.get().playTrack(item, this.queue);
                }
              })
            }
          }, (item: Track, index: number) => `${item.uid}_${index}_${this.isDarkMode}`)
        }
        .width('100%')
        .padding({ left: 10, right: 10 })
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .contentEndOffset(Math.max(20, this.bottomSafeVp + 10))
      }
    }
    .width('100%')
    .height('72%')
    .padding({ top: 10 })
    .backgroundColor(Color.Transparent)
    .backgroundEffect(
      this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('sheet', this.isDarkMode) : undefined
    )
    .borderRadius({ topLeft: WhaleTheme.RADIUS_XL, topRight: WhaleTheme.RADIUS_XL })
    .border(
      this.materialRev >= 0 ? this.sheetDrawerBorder() : { width: { top: 0.5 }, color: this.npDrawerBorder() }
    )
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('sheet', this.isDarkMode) : undefined)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const h = Number(newVal.height);
      if (h > 0 && Math.abs(h - this.queueDrawerH) > 0.5) {
        this.queueDrawerH = h;
      }
    })
    .clipShape(
      SmoothCorner.createTopClipShape(
        this.resolvedHostW(),
        this.queueDrawerH > 0 ? this.queueDrawerH : Math.ceil(this.resolvedHostH() * 0.72),
        WhaleTheme.RADIUS_XL
      )
    )
    .translate({ y: Math.max(0, this.queueDragY) })
    .transition(WhaleTheme.bottomDrawerTransition())
  }

  private actionDrawerSubTitle(): string {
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

  @Builder
  ActionDrawerMenuRow(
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
            .fontColor([enabled ? this.npIconPrimary() : this.npTextMuted()])
        }
        .width(34)
        .height(34)
        .borderRadius(10)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.npIconSoftBg())

        Text(title)
          .fontSize(WhaleTheme.BODY_L)
          .fontWeight(FontWeight.Medium)
          .fontColor(enabled ? this.npTextPrimary() : this.npTextMuted())
          .layoutWeight(1)
          .maxLines(1)

        if (trailing.length > 0) {
          Text(trailing)
            .fontSize(WhaleTheme.BODY_S)
            .fontWeight(highlightTrailing ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(highlightTrailing ? this.npAccent() : this.npTextSecondary())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 140 })
        }

        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(14)
          .fontColor([this.npTextMuted()])
      }
      .width('100%')
      .height(54)
      .padding({ left: 14, right: 14 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor(Color.Transparent)
    .enabled(enabled)
    .onClick(() => {
      onTap();
    })
  }

  @Builder
  TrackActionDrawer() {
    Column({ space: 12 }) {
      // 顶栏手势区：支持跟手向下拖拉压回底部收起
      Column({ space: 10 }) {
        Column()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.npDrawerHandle())
          .alignSelf(ItemAlign.Center)

        Stack({ alignContent: Alignment.Center }) {
          if (this.actionSubPage === 'root') {
            Row({ space: 12 }) {
              G2Artwork({
                imageUrl: this.normalizedArtworkUrl(),
                fixedSize: 44,
                radius: 10,
                placeholderIcon: $r('sys.symbol.music_fill'),
                iconSize: 20,
                withShadow: false,
                placeholderBg: this.npIconSoftBg(),
                placeholderTint: this.npTextMuted()
              })

              Column({ space: 2 }) {
                Text(this.currentTrack?.title ?? '暂无播放曲目')
                  .fontSize(WhaleTheme.BODY_L)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.npTextPrimary())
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
                  .fontColor(this.npTextSecondary())
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.xmark'))
                  .fontSize(15)
                  .fontColor([this.npTextPrimary()])
              }
              .width(34)
              .height(34)
              .backgroundColor(this.npIconSoftBg())
              .accessibilityText('关闭菜单')
              .onClick(() => {
                this.setActionDrawerOpen(false);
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
                  .fontColor([this.npTextPrimary()])
              }
              .width(34)
              .height(34)
              .backgroundColor(this.npIconSoftBg())
              .accessibilityText('返回菜单')
              .onClick(() => {
                this.navigateActionSubPage('root');
              })

              Text(this.actionDrawerSubTitle())
                .fontSize(WhaleTheme.SUBTITLE_L)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.npTextPrimary())
                .layoutWeight(1)

              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.xmark'))
                  .fontSize(15)
                  .fontColor([this.npTextPrimary()])
              }
              .width(34)
              .height(34)
              .backgroundColor(this.npIconSoftBg())
              .accessibilityText('关闭菜单')
              .onClick(() => {
                this.setActionDrawerOpen(false);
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
            this.actionDragY = Math.max(0, event.offsetY);
          })
          .onActionEnd((event: GestureEvent) => {
            if (this.actionDragY > 84 || event.velocityY > 560) {
              this.setActionDrawerOpen(false);
            } else {
              this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_GESTURE }, () => {
                this.actionDragY = 0;
              });
            }
          })
      )

      // 一级/二级内容容器统一启用裁剪与定向滑动过渡，进出二级抽屉页面流畅衔接
      Column() {
        if (this.actionSubPage === 'root') {
          Column() {
            this.ActionDrawerMenuRow(
              $r('sys.symbol.person'),
              '歌手信息',
              this.currentTrack !== null ? this.currentTrack.artist : '',
              this.currentTrack !== null,
              false,
              () => {
                const artists = this.parsedTrackArtists();
                if (artists.length > 1) {
                  this.navigateActionSubPage('artist');
                } else {
                  this.openArtistPage(undefined, undefined, true);
                }
              }
            )

            Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 60, right: 14 })

            this.ActionDrawerMenuRow(
              $r('sys.symbol.opticaldisc'),
              '专辑信息',
              (this.currentTrack?.album ?? '').trim().length > 0 ? this.currentTrack!.album!.trim() : '暂无专辑',
              this.currentTrack !== null && (this.currentTrack.album ?? '').trim().length > 0,
              false,
              () => {
                this.openAlbumPage(true);
              }
            )

            Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 60, right: 14 })

            this.ActionDrawerMenuRow(
              $r('sys.symbol.plus_square'),
              '添加到歌单',
              this.customPlaylists().length > 0 ? `${this.customPlaylists().length} 个歌单` : '暂无歌单',
              this.currentTrack !== null,
              false,
              () => {
                this.navigateActionSubPage('playlist');
              }
            )

            Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 60, right: 14 })

            this.ActionDrawerMenuRow(
              $r('sys.symbol.arrow_down_circle'),
              '下载',
              this.downloadRowSummary(),
              this.currentTrack !== null,
              this.highestDownloadedTier() !== null,
              () => {
                this.navigateActionSubPage('download');
              }
            )

            Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 60, right: 14 })

            this.ActionDrawerMenuRow(
              $r('sys.symbol.waveform_circle'),
              '音质',
              this.currentQualityDisplayLabel(),
              this.currentTrack !== null && !this.currentSource?.is_local,
              true,
              () => {
                this.navigateActionSubPage('quality');
              }
            )

            Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 60, right: 14 })

            this.ActionDrawerMenuRow(
              $r('sys.symbol.clock'),
              '定时关闭',
              this.sleepTimerSummary(),
              true,
              this.sleepTimerMode !== 'off',
              () => {
                this.navigateActionSubPage('sleepTimer');
              }
            )
          }
          .width('100%')
          .backgroundColor(this.npDrawerCardBg())
          .borderRadius(WhaleTheme.RADIUS_MD)
          .clip(true)
          .transition(
            TransitionEffect.OPACITY
              .combine(TransitionEffect.translate({ x: -34 }))
              .animation({ curve: curves.springMotion(0.36, 1.0) })
          )
        } else if (this.actionSubPage === 'artist') {
          Column() {
            ForEach(this.parsedTrackArtists(), (target: ResolvedArtistTarget, idx: number) => {
              Column() {
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  Row({ space: 12 }) {
                    SymbolGlyph($r('sys.symbol.person'))
                      .fontSize(18)
                      .fontColor([this.npIconPrimary()])
                    Text(target.name)
                      .fontSize(WhaleTheme.BODY_L)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.npTextPrimary())
                      .layoutWeight(1)
                      .maxLines(1)
                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(14)
                      .fontColor([this.npTextMuted()])
                  }
                  .width('100%')
                  .height(52)
                  .padding({ left: 16, right: 16 })
                }
                .width('100%')
                .backgroundColor(Color.Transparent)
                .onClick(() => {
                  this.openArtistPage(target.name, target.id, true);
                })

                if (idx < this.parsedTrackArtists().length - 1) {
                  Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 16, right: 16 })
                }
              }
            }, (target: ResolvedArtistTarget, idx: number) => `${target.name}_${idx}`)
          }
          .width('100%')
          .backgroundColor(this.npDrawerCardBg())
          .borderRadius(WhaleTheme.RADIUS_MD)
          .clip(true)
          .transition(
            TransitionEffect.OPACITY
              .combine(TransitionEffect.translate({ x: 46 }))
              .animation({ curve: curves.springMotion(0.36, 1.0) })
          )
        } else if (this.actionSubPage === 'playlist') {
          Column() {
            if (this.customPlaylists().length === 0) {
              Column({ space: 6 }) {
                Text('暂无自定义歌单')
                  .fontSize(WhaleTheme.BODY_L)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.npTextPrimary())
                Text('请先在「我的」页新建歌单后再收藏曲目')
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(this.npTextSecondary())
              }
              .width('100%')
              .padding(24)
              .backgroundColor(this.npDrawerCardBg())
              .borderRadius(WhaleTheme.RADIUS_MD)
            } else {
              List() {
                ForEach(this.customPlaylists(), (pl: Playlist, idx: number) => {
                  ListItem() {
                    Column() {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
                        Row({ space: 12 }) {
                          SymbolGlyph($r('sys.symbol.music_note_list'))
                            .fontSize(18)
                            .fontColor([this.npAccent()])
                          Text(pl.name)
                            .fontSize(WhaleTheme.BODY_L)
                            .fontWeight(FontWeight.Medium)
                            .fontColor(this.npTextPrimary())
                            .layoutWeight(1)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                          Text(`${pl.track_count} 首`)
                            .fontSize(WhaleTheme.BODY_S)
                            .fontColor(this.npTextSecondary())
                        }
                        .width('100%')
                        .height(52)
                        .padding({ left: 16, right: 16 })
                      }
                      .width('100%')
                      .backgroundColor(Color.Transparent)
                      .onClick(async () => {
                        if (this.currentTrack !== null) {
                          await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.currentTrack]);
                          WhaleStore.get().refreshPlaylists();
                          WhaleStore.get().showSuccess(`已添加到歌单「${pl.name}」`);
                        }
                        this.setActionDrawerOpen(false);
                      })

                      if (idx < this.customPlaylists().length - 1) {
                        Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 16, right: 16 })
                      }
                    }
                  }
                }, (pl: Playlist) => pl.id)
              }
              .width('100%')
              .constraintSize({ maxHeight: 280 })
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
              .backgroundColor(this.npDrawerCardBg())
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
          // 下载提供标准 / 高品质 / 极高 / 无损 4 档，已下载档位清晰标注，下载更高档位时自动升级并删除低音质旧文件
          Column() {
            ForEach(this.displayedDownloadOptions(), (opt: QualityOption, idx: number) => {
              Column() {
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  Row({ space: 10 }) {
                    Text(opt.label)
                      .fontSize(WhaleTheme.BODY_L)
                      .fontWeight(
                        this.downloadStateForTier(opt.tier) === 'completed' ? FontWeight.Bold : FontWeight.Medium
                      )
                      .fontColor(
                        this.downloadStateForTier(opt.tier) === 'completed' ? this.npAccent() : this.npTextPrimary()
                      )
                      .layoutWeight(1)

                    if (this.downloadStateForTier(opt.tier) === 'completed') {
                      Row({ space: 6 }) {
                        Text('已下载')
                          .fontSize(WhaleTheme.BODY_S)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(this.npAccent())
                        SymbolGlyph($r('sys.symbol.checkmark'))
                          .fontSize(16)
                          .fontColor([this.npAccent()])
                      }
                      .alignItems(VerticalAlign.Center)
                    } else if (this.downloadStateForTier(opt.tier) === 'active') {
                      Text('下载中')
                        .fontSize(WhaleTheme.BODY_S)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(this.npAccent())
                    } else {
                      Row({ space: 6 }) {
                        if (
                          this.highestDownloadedTier() !== null
                          && this.downloadQualityRank(opt.tier) > this.downloadQualityRank(this.highestDownloadedTier()!)
                        ) {
                          Text('升级')
                            .fontSize(WhaleTheme.CAPTION_L)
                            .fontWeight(FontWeight.Medium)
                            .fontColor(this.npAccent())
                        }
                        SymbolGlyph($r('sys.symbol.arrow_down_circle'))
                          .fontSize(18)
                          .fontColor([this.npAccent()])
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
                .onClick(() => {
                  const st = this.downloadStateForTier(opt.tier);
                  this.downloadCurrentWithQuality(opt.tier, opt.label);
                  if (st === 'none') {
                    this.setActionDrawerOpen(false);
                  }
                })

                if (idx < this.displayedDownloadOptions().length - 1) {
                  Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 16, right: 16 })
                }
              }
            }, (opt: QualityOption) => `act_dl_${opt.id}_${this.downloadStateForTier(opt.tier)}_${this.highestDownloadedTier() ?? ''}`)
          }
          .width('100%')
          .backgroundColor(this.npDrawerCardBg())
          .borderRadius(WhaleTheme.RADIUS_MD)
          .clip(true)
          .transition(
            TransitionEffect.OPACITY
              .combine(TransitionEffect.translate({ x: 46 }))
              .animation({ curve: curves.springMotion(0.36, 1.0) })
          )
        } else if (this.actionSubPage === 'quality') {
          // 单曲音质选择保留动态细粒度可用档位，允许切换更高音质并自动匹配对应播放源
          List() {
            ForEach(this.displayedQualityOptions(), (opt: QualityOption, idx: number) => {
              ListItem() {
                Column() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 12 }) {
                      Text(opt.label)
                        .fontSize(WhaleTheme.BODY_L)
                        .fontWeight(this.isCurrentQualityOption(opt) ? FontWeight.Bold : FontWeight.Medium)
                        .fontColor(this.isCurrentQualityOption(opt) ? this.npAccent() : this.npTextPrimary())
                        .layoutWeight(1)
                      if (this.isCurrentQualityOption(opt)) {
                        SymbolGlyph($r('sys.symbol.checkmark'))
                          .fontSize(17)
                          .fontColor([this.npAccent()])
                      }
                    }
                    .width('100%')
                    .height(52)
                    .padding({ left: 16, right: 16 })
                  }
                  .width('100%')
                  .backgroundColor(Color.Transparent)
                  .onClick(() => {
                    this.setActionDrawerOpen(false);
                    WhaleStore.get().switchQuality(opt.id, opt.label);
                  })

                  if (idx < this.displayedQualityOptions().length - 1) {
                    Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 16, right: 16 })
                  }
                }
              }
            }, (opt: QualityOption) => `act_q_${opt.id}_${this.currentSource?.quality_id ?? this.appSettings.preferred_quality}`)
          }
          .width('100%')
          .constraintSize({ maxHeight: 300 })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .backgroundColor(this.npDrawerCardBg())
          .borderRadius(WhaleTheme.RADIUS_MD)
          .transition(
            TransitionEffect.OPACITY
              .combine(TransitionEffect.translate({ x: 46 }))
              .animation({ curve: curves.springMotion(0.36, 1.0) })
          )
        } else if (this.actionSubPage === 'sleepTimer') {
          Scroll() {
            Column({ space: 10 }) {
              // 7.1 顶部实时剩余倒计时状态条
              if (this.sleepTimerMode !== 'off') {
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.clock'))
                    .fontSize(16)
                    .fontColor([this.npAccent()])
                  Text(
                    this.sleepTimerMode === 'waiting_track_end'
                      ? '倒计时已结束，等待当前歌曲播完后关闭应用'
                      : (this.sleepTimerFinishTrack
                        ? `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)} · 播完当前歌曲后关闭`
                        : `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)} 后关闭应用`)
                  )
                    .fontSize(WhaleTheme.BODY_S)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.npAccent())
                    .layoutWeight(1)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .width('100%')
                .padding({ left: 14, right: 14, top: 10, bottom: 10 })
                .backgroundColor(this.npIconActiveBg())
                .borderRadius(WhaleTheme.RADIUS_MD)
              }

              // 预设时长选项（含实时剩余时长标注）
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
                              ? this.npAccent()
                              : this.npTextPrimary()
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
                            .fontColor(this.npAccent())
                        }

                        if (
                          (preset === 0 && this.sleepTimerMode === 'off')
                          || (preset > 0 && this.sleepTimerMode !== 'off' && this.sleepTimerSelectedMin === preset)
                        ) {
                          SymbolGlyph($r('sys.symbol.checkmark'))
                            .fontSize(17)
                            .fontColor([this.npAccent()])
                        }
                      }
                      .width('100%')
                      .height(48)
                      .padding({ left: 16, right: 16 })
                    }
                    .width('100%')
                    .backgroundColor(Color.Transparent)
                    .onClick(() => {
                      if (preset === 0) {
                        WhaleStore.get().cancelSleepTimer();
                      } else {
                        WhaleStore.get().setSleepTimerMinutes(preset);
                      }
                    })

                    if (idx < 4) {
                      Divider().color(this.npDrawerDivider()).strokeWidth(0.5).margin({ left: 16, right: 16 })
                    }
                  }
                }, (preset: number) => `sleep_${preset}`)
              }
              .width('100%')
              .backgroundColor(this.npDrawerCardBg())
              .borderRadius(WhaleTheme.RADIUS_MD)
              .clip(true)

              // 7.2 独立开关：「播完当前歌曲后关闭」
              Row({ space: 12 }) {
                Column({ space: 2 }) {
                  Text('播完当前歌曲后关闭')
                    .fontSize(WhaleTheme.BODY_M)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.npTextPrimary())
                  Text('定时结束时若正在播歌，播完当前歌曲后再关闭应用')
                    .fontSize(WhaleTheme.CAPTION_L)
                    .fontColor(this.npTextSecondary())
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Toggle({ type: ToggleType.Switch, isOn: this.sleepTimerFinishTrack })
                  .selectedColor(this.npAccent())
                  .onChange((isOn: boolean) => {
                    WhaleStore.get().setSleepTimerFinishTrack(isOn);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
              .backgroundColor(this.npDrawerCardBg())
              .borderRadius(WhaleTheme.RADIUS_MD)
              .alignItems(VerticalAlign.Center)

              // 7.3 底部「自定义」分钟输入行（键盘回车立即生效倒计时）
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text('自定义')
                    .fontSize(WhaleTheme.BODY_L)
                    .fontWeight(this.isCustomSleepActive() ? FontWeight.Bold : FontWeight.Medium)
                    .fontColor(this.isCustomSleepActive() ? this.npAccent() : this.npTextPrimary())
                  if (this.isCustomSleepActive()) {
                    Text(
                      this.sleepTimerMode === 'waiting_track_end'
                        ? `${this.sleepTimerSelectedMin} 分钟 · 等待播完`
                        : `剩余 ${this.formatRemainMMSS(this.sleepTimerRemainSec)}`
                    )
                      .fontSize(WhaleTheme.CAPTION_L)
                      .fontColor(this.npAccent())
                  } else {
                    Text('输入时间后按回车立即生效')
                      .fontSize(WhaleTheme.CAPTION_L)
                      .fontColor(this.npTextSecondary())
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
                    .fontColor(this.npTextPrimary())
                    .placeholderColor(this.npTextMuted())
                    .backgroundColor(this.npIconSoftBg())
                    .borderRadius(WhaleTheme.RADIUS_SM)
                    .padding({ left: 10, right: 10 })
                    .onChange((val: string) => {
                      this.customSleepMinText = val.replace(/[^0-9]/g, '').slice(0, 4);
                    })
                    .onSubmit(() => {
                      this.applyCustomSleepTimer();
                    })

                  Text('分钟')
                    .fontSize(WhaleTheme.BODY_M)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.npTextSecondary())
                }
                .alignItems(VerticalAlign.Center)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .backgroundColor(this.npDrawerCardBg())
              .borderRadius(WhaleTheme.RADIUS_MD)
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxHeight: Math.min(440, this.resolvedHostH() * 0.62) })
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
    .border(
      this.materialRev >= 0 ? this.sheetDrawerBorder() : { width: { top: 0.5 }, color: this.npDrawerBorder() }
    )
    .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('sheet', this.isDarkMode) : undefined)
    .clip(true)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const h = Number(newVal.height);
      if (h > 0 && Math.abs(h - this.actionDrawerH) > 0.5) {
        this.actionDrawerH = h;
      }
    })
    .translate({ y: Math.max(0, this.actionDragY) })
    .transition(WhaleTheme.bottomDrawerTransition())
  }

  // ───────────────────────── 主渲染入口 ─────────────────────────

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 深色纵深背景遮罩：绑定独立 cardOpacity 随卡片溶解同步清退，不拖尾遮暗底层页面
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .opacity((this.isDarkMode ? 0.44 : 0.24) * Math.max(0, Math.min(1, this.cardOpacity)))
        .hitTestBehavior(HitTestMode.None)

      // 以 Dock 播控区为起点与终点的可形变容器壳
      Stack({ alignContent: Alignment.TopStart }) {
        // 1. 封面柔焦弥散流光 + 深浅色自适应背景（复用封面内存缓存、纯 GPU 模糊合成，兼顾色系氛围与 120fps 性能）
        Stack() {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(this.isDarkMode ? '#0A0C12' : '#EEF2F7')

          if (this.normalizedArtworkUrl().length > 0 && !this.coverLoadFailed) {
            Image(this.normalizedArtworkUrl())
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Cover)
              .scale({ x: 1.65, y: 1.65 })
              .blur(90)
              .saturate(this.isDarkMode ? 1.25 : 1.18)
              .opacity(this.isDarkMode ? 0.56 : 0.30)
              .hitTestBehavior(HitTestMode.None)
          } else {
            Column()
              .width('100%')
              .height('100%')
              .linearGradient({
                angle: 170,
                colors: this.isDarkMode
                  ? [[this.haloColor(), 0.0], ['#141824', 0.56], ['#090B12', 1.0]]
                  : [['#DCE9FA', 0.0], ['#EEF3FA', 0.52], ['#F4F6FA', 1.0]]
              })
              .hitTestBehavior(HitTestMode.None)
          }

          // 深浅色对比度保护柔雾层：确保任意亮/饱和封面下文字、歌词与图标始终清晰可读
          Column()
            .width('100%')
            .height('100%')
            .linearGradient({
              angle: 180,
              colors: this.isDarkMode
                ? [['#5C0A0D14', 0.0], ['#9E0C0F18', 0.52], ['#E6090B12', 1.0]]
                : [['#94FFFFFF', 0.0], ['#C7F2F5FA', 0.52], ['#EBF2F5FA', 1.0]]
            })
            .hitTestBehavior(HitTestMode.None)
        }
        .width('100%')
        .height('100%')
        .clip(true)

        // 2. 贴近 Dock 形态时的横向迷你播控渐变层
        this.MiniMorphPreview()

        // 3. 内部宽度对齐缩放画布（左右始终贴边铺满容器，绝无空边或文字裁切）
        Stack({ alignContent: Alignment.Bottom }) {
          if (this.breakpoint === 'sm') {
            // ── 窄屏（华为音乐式封面页 ↔ 歌词页同轴共享元素布局）──
            Stack({ alignContent: Alignment.TopStart }) {
              // 顶部固定导航行
              Column() {
                this.TopHeaderBar()
              }
              .width('100%')
              .position({ x: 0, y: this.headerTop() })
              .zIndex(10)

              // A. 封面主页信息行（大封面下方；非当前页彻底隐藏以防子节点截获点击）
              Column() {
                this.CoverTrackMetaRow()
              }
              .width('100%')
              .padding({ left: 20, right: 20 })
              .position({ x: 0, y: this.coverMetaY() })
              .opacity(Math.max(0, 1 - this.clampedPage() * 1.9))
              .translate({ x: -this.clampedPage() * 110 })
              .visibility(!this.isPageTransitioning && this.pageP > 0.98 ? Visibility.None : Visibility.Visible)
              .zIndex(this.pageP < 0.5 ? 6 : 1)
              .hitTestBehavior(this.pageP < 0.5 ? HitTestMode.Default : HitTestMode.None)

              // A2. 封面与进度条之间的 1–2 行实时同步歌词（点击切至完整歌词页）
              Column() {
                this.CoverInlineLyricsRow()
              }
              .width('100%')
              .height(this.coverInlineLyricsH())
              .padding({ left: 20, right: 20 })
              .justifyContent(FlexAlign.Center)
              .position({ x: 0, y: this.coverInlineLyricsY() })
              .opacity(Math.max(0, 1 - this.clampedPage() * 2.2))
              .translate({ x: -this.clampedPage() * 96 })
              .visibility(!this.isPageTransitioning && this.pageP > 0.98 ? Visibility.None : Visibility.Visible)
              .zIndex(this.pageP < 0.5 ? 5 : 1)
              .hitTestBehavior(this.pageP < 0.5 ? HitTestMode.Default : HitTestMode.None)
              .onClick(() => {
                if (this.breakpoint === 'sm') {
                  this.switchPage(1);
                }
              })

              // B. 歌词页迷你头部信息（缩小后 46vp 封面右侧；处于封面页时彻底 Visibility.None 防止吃掉红心点击）
              Row({ space: 10 }) {
                Column({ space: 2 }) {
                  Text(this.currentTrack?.title ?? '歌词')
                    .fontSize(15)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.npTextPrimary())
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .onClick(() => {
                      this.switchPage(0);
                    })
                  if (this.currentTrack !== null && this.parsedTrackArtists().length > 1) {
                    Text(this.currentTrack.artist)
                      .fontSize(12)
                      .fontColor(this.npTextSecondary())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .padding({ top: 2, bottom: 2 })
                      .bindMenu(this.ArtistPickerMenu(), {
                        systemMaterial: WhaleTheme.createThickMaterial()
                      })
                  } else {
                    Text(this.currentTrack?.artist ?? '')
                      .fontSize(12)
                      .fontColor(this.npTextSecondary())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .padding({ top: 2, bottom: 2 })
                      .onClick(() => {
                        this.openArtistPage();
                      })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Button({ type: ButtonType.Circle, stateEffect: true }) {
                  SymbolGlyph(this.isFavorite() ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
                    .fontSize(20)
                    .fontColor([this.isFavorite() ? '#F43F5E' : this.npIconPrimary()])
                }
                .width(40)
                .height(40)
                .backgroundColor(Color.Transparent)
                .accessibilityText(this.isFavorite() ? '取消喜欢' : '喜欢')
                .onClick(() => {
                  if (this.currentTrack !== null) {
                    WhaleStore.get().toggleFavorite(this.currentTrack);
                  }
                })
              }
              .position({ x: 82, y: this.miniCoverY() + 3 })
              .width(Math.max(160, this.resolvedHostW() - 104))
              .opacity(Math.max(0, (this.clampedPage() - 0.2) / 0.8))
              .translate({ x: (1 - this.clampedPage()) * 90 })
              .visibility(!this.isPageTransitioning && this.pageP < 0.02 ? Visibility.None : Visibility.Visible)
              .zIndex(this.pageP >= 0.5 ? 6 : 1)
              .hitTestBehavior(this.pageP >= 0.5 ? HitTestMode.Default : HitTestMode.None)

              // C. 歌词主阅读视口 + 右下角合并的单一「词」按钮（封面页时设为 Visibility.None 避免内部 List 拦截收藏按钮点击）
              Stack({ alignContent: Alignment.BottomEnd }) {
                Column() {
                  this.LyricsScrollArea()
                }
                .width('100%')
                .height('100%')
                .padding({ left: 16, right: 16 })

                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  SymbolGlyph($r('sys.symbol.lyrics_square'))
                    .fontSize(21)
                    .fontColor([this.showLyricDrawer ? this.npAccent() : this.npIconPrimary()])
                }
                .width(38)
                .height(38)
                .padding(0)
                .backgroundColor(this.showLyricDrawer ? this.npIconActiveBg() : this.npIconSoftBg())
                .borderRadius(10)
                .clipShape(SmoothCorner.createClipShape(38, 38, 10))
                .margin({ right: 22, bottom: 10 })
                .accessibilityText('歌词设置')
                .onClick(() => {
                  this.setLyricDrawerOpen(true);
                })
              }
              .width('100%')
              .height(
                Math.max(
                  180,
                  (this.controlsCoverY() + this.CONTROLS_LYRICS_SHIFT) - 12 - (this.miniCoverY() + this.miniCoverSize() + 12)
                )
              )
              .position({ x: 0, y: this.miniCoverY() + this.miniCoverSize() + 12 })
              .opacity(Math.max(0, (this.clampedPage() - 0.2) / 0.8))
              .translate({ x: (1 - this.clampedPage()) * 90 })
              .visibility(!this.isPageTransitioning && this.pageP < 0.02 ? Visibility.None : Visibility.Visible)
              .zIndex(this.pageP >= 0.5 ? 5 : 1)
              .hitTestBehavior(this.pageP >= 0.5 ? HitTestMode.Default : HitTestMode.None)

              // D. 公共底部主播控（封面页与底栏保持 28vp 间距；歌词页平滑下沉释放歌词视野）
              Column() {
                this.PlaybackControlsSection()
              }
              .width('100%')
              .padding({ left: 20, right: 20 })
              .position({
                x: 0,
                y: this.controlsCoverY() + this.clampedPage() * this.CONTROLS_LYRICS_SHIFT
              })
              .zIndex(7)

              // E. 封面主页底部 3 枚纯图标工具（音质 · 下载 · 加歌单，整体上移）
              Column() {
                this.BottomThreeIconBar()
              }
              .width('100%')
              .position({
                x: 0,
                y: this.bottomThreeBarY()
              })
              .opacity(Math.max(0, 1 - this.clampedPage() * 2.1))
              .translate({ x: -this.clampedPage() * 90 })
              .visibility(!this.isPageTransitioning && this.pageP > 0.98 ? Visibility.None : Visibility.Visible)
              .zIndex(this.pageP < 0.5 ? 7 : 1)
              .hitTestBehavior(this.pageP < 0.5 ? HitTestMode.Default : HitTestMode.None)
            }
            .width('100%')
            .height('100%')
          } else {
            // ── 宽屏（左右分栏：左侧封面与播控，右侧大视野歌词与「词」设置按钮）──
            Column({ space: 12 }) {
              Column() {
                this.TopHeaderBar()
              }
              .width('100%')
              .padding({ top: this.headerTop() })

              Row({ space: 28 }) {
                Column({ space: 20 }) {
                  Blank().layoutWeight(1)
                  Column() {
                    G2Artwork({
                      imageUrl: this.normalizedArtworkUrl(),
                      fixedSize: 244,
                      radius: WhaleTheme.RADIUS_HERO_COVER,
                      placeholderIcon: $r('sys.symbol.music_fill'),
                      iconSize: 80,
                      withShadow: true,
                      placeholderBg: this.npIconSoftBg(),
                      placeholderTint: this.npTextMuted()
                    })
                  }
                  .onClick(() => {
                    this.setActionDrawerOpen(true);
                  })
                  Blank().layoutWeight(1)
                  this.CoverTrackMetaRow()
                  this.CoverInlineLyricsRow()
                  this.PlaybackControlsSection()
                  this.BottomThreeIconBar()
                }
                .layoutWeight(1)
                .height('100%')
                .padding({ bottom: this.bottomBarPadding() })

                Stack({ alignContent: Alignment.BottomEnd }) {
                  this.LyricsScrollArea()
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    SymbolGlyph($r('sys.symbol.lyrics_square'))
                      .fontSize(21)
                      .fontColor([this.showLyricDrawer ? this.npAccent() : this.npIconPrimary()])
                  }
                  .width(38)
                  .height(38)
                  .padding(0)
                  .backgroundColor(this.showLyricDrawer ? this.npIconActiveBg() : this.npIconSoftBg())
                  .borderRadius(10)
                  .clipShape(SmoothCorner.createClipShape(38, 38, 10))
                  .margin({ right: 8, bottom: 8 })
                  .accessibilityText('歌词设置')
                  .onClick(() => {
                    this.setLyricDrawerOpen(true);
                  })
                }
                .layoutWeight(1)
                .height('100%')
                .padding({ bottom: this.bottomBarPadding() })
              }
              .layoutWeight(1)
              .width('100%')
              .padding({ left: 28, right: 28 })
            }
            .width('100%')
            .height('100%')
          }

        }
        .width(this.resolvedHostW())
        .height(this.resolvedHostH())
        .position({
          x: (this.morphBoxW() - this.resolvedHostW()) / 2,
          y: (this.morphBoxH() - this.resolvedHostH()) / 2
        })
        .scale({
          x: this.widthScale(),
          y: this.widthScale(),
          centerX: this.resolvedHostW() / 2,
          centerY: this.resolvedHostH() / 2
        })
        .translate({ x: this.directRestoreSlideX })
        .opacity(this.playerCanvasOpacity())

        // 4. 窄屏共享专辑封面（直接从 Dock 小圆封面飞跃到居中大封面或歌词 46vp 封面）
        if (this.breakpoint === 'sm') {
          this.SharedCoverView()
        }

        // 5. 待播队列、歌词设置与更多操作底部抽屉：保持外层 Stack 常驻，避免关闭瞬间销毁容器吞掉子抽屉压回底部的退出转场
        Stack({ alignContent: Alignment.Bottom }) {
          if (this.showQueuePanel) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#66000000')
              .transition(WhaleTheme.bottomDrawerScrimTransition())
              .onClick(() => {
                this.setQueueDrawerOpen(false);
              })

            this.QueueOverlay()
          }

          if (this.showLyricDrawer) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#66000000')
              .transition(WhaleTheme.bottomDrawerScrimTransition())
              .onClick(() => {
                this.setLyricDrawerOpen(false);
              })

            this.LyricSettingsDrawer()
          }

          if (this.showActionDrawer) {
            Column()
              .width('100%')
              .height('100%')
              .backgroundColor('#66000000')
              .transition(WhaleTheme.bottomDrawerScrimTransition())
              .onClick(() => {
                this.setActionDrawerOpen(false);
              })

            this.TrackActionDrawer()
          }
        }
        .width('100%')
        .height('100%')
        .zIndex(30)
        .hitTestBehavior(
          (this.showQueuePanel || this.showLyricDrawer || this.showActionDrawer)
            ? HitTestMode.Default
            : HitTestMode.None
        )
      }
      .width(this.morphBoxW())
      .height(this.morphBoxH())
      // 仅使用 GPU 原生可逐帧插值的 borderRadius + clip(true)，避免 PathShape clipShape 在 animateTo 松手瞬间失效变直角
      .borderRadius(this.morphBoxRadius())
      .clip(true)
      // 独立 GPU 动画轨道：cardBlur 与 cardOpacity 按「前慢后快」曲线提前溶解至 0，收口阶段零模糊遮挡与突跳
      .blur(this.cardBlur)
      .opacity(Math.max(0, Math.min(1, this.cardOpacity)))
      .position({ x: this.morphBoxX(), y: this.morphBoxY() })
      .shadow({
        radius: 28 * Math.max(0, Math.min(1, this.cardOpacity)),
        color: '#55000000',
        offsetY: 12 * Math.max(0, Math.min(1, this.cardOpacity))
      })
      // 手势挂在整层 morph 外壳上，确保从大封面或信息区任意处都能跟手横滑切歌词与下拉缩回播控台，并避让底部进度条拖动区
      .gesture(
        GestureGroup(
          GestureMode.Exclusive,
          PanGesture({ direction: PanDirection.Horizontal, distance: 14 })
            .onActionStart((event: GestureEvent) => {
              const touchY = event.fingerList.length > 0 ? event.fingerList[0].localY : 0;
              const sliderZoneTop = this.controlsCoverY() - 8;
              this.allowHorizontalSwipe = this.breakpoint === 'sm'
                && !this.showQueuePanel
                && !this.showLyricDrawer
                && !this.showActionDrawer
                && !this.isSeeking
                && touchY < sliderZoneTop;
              this.dragStartPageP = this.pageP;
              if (this.allowHorizontalSwipe) {
                this.pageAnimSeq++;
                this.isPageTransitioning = true;
              }
            })
            .onActionUpdate((event: GestureEvent) => {
              if (this.allowHorizontalSwipe) {
                const span = Math.max(200, this.resolvedHostW() * 0.72);
                this.pageP = Math.max(0, Math.min(1, this.dragStartPageP - event.offsetX / span));
              }
            })
            .onActionEnd((event: GestureEvent) => {
              if (!this.allowHorizontalSwipe) {
                return;
              }
              this.allowHorizontalSwipe = false;
              let target = this.pageP >= 0.5 ? 1 : 0;
              if (event.offsetX < -32 || event.velocityX < -320) {
                target = 1;
              } else if (event.offsetX > 32 || event.velocityX > 320) {
                target = 0;
              }
              this.switchPage(target, event.velocityX);
            })
            .onActionCancel(() => {
              if (this.allowHorizontalSwipe) {
                this.allowHorizontalSwipe = false;
                this.switchPage(this.pageP >= 0.5 ? 1 : 0, 0);
              }
            }),
          PanGesture({ direction: PanDirection.Down, distance: 14 })
            .onActionStart((event: GestureEvent) => {
              const touchY = event.fingerList.length > 0 ? event.fingerList[0].localY : 999;
              this.allowVerticalDismiss = this.breakpoint === 'sm'
                && !this.showQueuePanel
                && !this.showLyricDrawer
                && !this.showActionDrawer
                && (this.pageP < 0.5 || touchY < this.headerBottom() + 72);
              this.dragStartOpenP = this.openP;
            })
            .onActionUpdate((event: GestureEvent) => {
              if (this.allowVerticalDismiss && event.offsetY > 0) {
                const ratio = event.offsetY / Math.max(360, this.resolvedHostH() * 0.62);
                const nextP = Math.max(0.18, Math.min(1, this.dragStartOpenP - ratio));
                this.openP = nextP;
                this.cardOpacity = this.dragOpacityForOpen(nextP);
                this.cardBlur = this.dragBlurForOpen(nextP);
                this.coverShrinkOpacity = this.dragCoverOpacityForOpen(nextP);
                AppStorage.setOrCreate<number>('wm_playerDragP', nextP);
              }
            })
            .onActionEnd((event: GestureEvent) => {
              if (!this.allowVerticalDismiss) {
                return;
              }
              this.allowVerticalDismiss = false;
              if (this.openP < 0.84 || event.velocityY > 750) {
                this.showNowPlaying = false;
                AppStorage.setOrCreate<number>('wm_playerDragP', -1);
              } else {
                AppStorage.setOrCreate<number>('wm_playerDragP', -1);
                this.animateOpenTo(1);
              }
            })
            .onActionCancel(() => {
              if (this.allowVerticalDismiss) {
                this.allowVerticalDismiss = false;
                AppStorage.setOrCreate<number>('wm_playerDragP', -1);
                this.animateOpenTo(1);
              }
            })
        )
      )
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w = typeof newVal.width === 'number' ? newVal.width : 0;
      const h = typeof newVal.height === 'number' ? newVal.height : 0;
      if (w > 0 && h > 0 && (Math.abs(w - this.hostW) > 0.5 || Math.abs(h - this.hostH) > 0.5)) {
        this.hostW = w;
        this.hostH = h;
      }
    })
    .visibility(this.isClosedIdle && !this.showNowPlaying ? Visibility.Hidden : Visibility.Visible)
    .hitTestBehavior(this.isClosedIdle && !this.showNowPlaying ? HitTestMode.None : HitTestMode.Default)
  }
}
