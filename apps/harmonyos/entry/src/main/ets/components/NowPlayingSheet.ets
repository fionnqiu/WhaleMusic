import { curves } from '@kit.ArkUI';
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
import { SheetNavParam } from './SheetDetailView';
import { NowPlayingBlurBackdrop } from './nowplaying/NowPlayingBlurBackdrop';
import { NowPlayingProgressBar } from './nowplaying/NowPlayingProgressBar';
import { NowPlayingLyricsPanel } from './nowplaying/NowPlayingLyricsPanel';
import {
  ActionDrawerSubPage,
  NowPlayingActionDrawer,
  NowPlayingLyricSettingsDrawer,
  NowPlayingQueueDrawer,
  ResolvedArtistTarget
} from './nowplaying/NowPlayingDrawers';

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

/**
 * HarmonyOS 7 华为音乐式一镜到底全屏播放页：
 * - 展开/收起：以底部 Dock 播控区域（`wm_dockPlayX/Y/W/H`）为精确起点与终点，
 *   整页画布（含封面、歌名、内联歌词、进度条与控制栏）随外框容器等比居中缩放并连续淡入淡出，形成流畅漏斗吸入动效；
 * - 封面主页 ↔ 歌词页（`sm`）：单一水平进度 `pageP`（0 → 1）实时驱动顶栏双点指示器拉伸、
 *   大封面缩小锚定至歌词页左上角 `46vp` 迷你封面、内联歌词淡出，以及底部主播控自然下沉释放歌词空间；
 * - 封面页信息层级：歌名与进度条之间展示 1–2 行实时同步歌词，底部 5 键播控与 4 枚工具图标（音质 · 下载 · 加歌单 · 更多操作）拉开舒适间距并整体上移；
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
  @StorageProp('wm_activeLyricIdx') activeLyricIdx: number = -1;
  @StorageProp('wm_lyricOffsetMs') lyricOffsetMs: number = 0;
  @StorageProp('wm_lyricSizeLevel') lyricSizeLevel: number = 1;
  @StorageProp('wm_showTranslation') showTranslation: boolean = true;
  @StorageProp('wm_favoriteUids') favoriteUids: string[] = [];
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_queue') queue: Track[] = [];
  @StorageProp('wm_queueIndex') queueIndex: number = -1;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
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
  /** 独立透明度轨道：与几何弹簧解耦，避免收口阶段拖尾残影 */
  @State private cardOpacity: number = 0;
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
  // 从歌手/专辑详情直返播放页时的轻量水平入场位移（全屏背景保持不透明以防透出「我的」页）
  @State private directRestoreSlideX: number = 0;
  @State private cachedParsedArtists: ResolvedArtistTarget[] = [];

  // 播控按钮交互动效状态（按压弹性缩放 & 符号轻弹触发计数）
  @State private playBtnPressed: boolean = false;
  @State private loopBounceTick: number = 0;
  @State private prevBounceTick: number = 0;
  @State private nextBounceTick: number = 0;
  @State private queueBounceTick: number = 0;
  @State private coverLoadFailed: boolean = false;
  @State private hostW: number = 0;
  @State private hostH: number = 0;

  private dragStartPageP: number = 0;
  private dragStartOpenP: number = 1;
  private pageAnimSeq: number = 0;
  private openAnimSeq: number = 0;
  private allowHorizontalSwipe: boolean = false;
  private allowVerticalDismiss: boolean = false;
  private navLookupBusy: boolean = false;

  aboutToAppear(): void {
    this.cachedParsedArtists = this.computeParsedTrackArtists();
    this.openP = this.showNowPlaying ? 1 : 0;
    this.cardOpacity = this.showNowPlaying ? 1 : 0;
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

  onTrackChanged(): void {
    this.coverLoadFailed = false;
    this.cachedParsedArtists = this.computeParsedTrackArtists();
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
        this.coverShrinkOpacity = 1;
        this.directRestoreSlideX = -24;
        if (restoreDrawer) {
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

  private animateOpenTo(target: number): void {
    const seq = ++this.openAnimSeq;
    if (this.openP < 0.05) {
      this.cardOpacity = 0;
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
        this.coverShrinkOpacity = 1;
      }
    });
  }

  private animateCloseToDock(): void {
    const seq = ++this.openAnimSeq;
    const o = this.clampedOpen();
    const dissolveDuration = Math.max(260, Math.round(380 * Math.pow(Math.max(0.08, o), 0.40)));
    const coverFadeDuration = Math.max(220, Math.round(320 * Math.pow(Math.max(0.08, o), 0.40)));

    this.getUIContext().animateTo({
      curve: curves.springMotion(0.48, 1.02),
      onFinish: () => {
        if (this.openAnimSeq === seq && !this.showNowPlaying) {
          this.isClosedIdle = true;
          this.pageP = 0;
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
      }
    });

    this.getUIContext().animateTo({
      duration: coverFadeDuration,
      curve: curves.cubicBezierCurve(0.45, 0.0, 0.55, 1.0)
    }, () => {
      if (this.openAnimSeq === seq) {
        this.coverShrinkOpacity = 0.25;
      }
    });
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

  private dragOpacityForOpen(openVal: number): number {
    const collapse = Math.max(0, Math.min(1, 1 - openVal));
    return Math.max(0.72, 1 - 0.34 * collapse * collapse * collapse);
  }

  /** 跟手下拉过程中歌曲封面的额外通透度：适度提高透明度（不透明度平滑降至约 0.62），减轻大封面的遮挡厚重感。 */
  private dragCoverOpacityForOpen(openVal: number): number {
    const collapse = Math.max(0, Math.min(1, 1 - openVal));
    return Math.max(0.58, 1 - 0.52 * Math.pow(collapse, 1.8));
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
      const localSid = this.currentSource.resolved_plugin_id ?? '';
      if (localSid === 'stream_cache') {
        return '本地缓存';
      }
      if (localSid === 'local_download') {
        return '已下载';
      }
      return '本地音频';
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
    if (this.cachedParsedArtists.length > 0 || this.currentTrack === null) {
      return this.cachedParsedArtists;
    }
    return this.computeParsedTrackArtists();
  }

  private computeParsedTrackArtists(): ResolvedArtistTarget[] {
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
                try {
                  await WhaleCoreBridge.addTracksToPlaylist(pl.id, [this.currentTrack]);
                  WhaleStore.get().refreshPlaylists();
                  WhaleStore.get().showSuccess(`已添加到歌单「${pl.name}」`);
                } catch (err) {
                  WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                }
              }
            })
        }, (pl: Playlist) => pl.id)
      }
    }
  }

  // ───────────────────────── 模块视图 Builders ─────────────────────────

  @Builder
  TopHeaderBar() {
    // 顶部栏：左 ∨ 收起 | 中 弹性拉伸双点指示器 | 右 对称透明占位（操作抽屉入口已移至底部操作栏）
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
        .responseRegion({ x: -6, y: -12, width: 64, height: 48 })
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

      Column()
        .width(40)
        .height(40)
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

        // 封面左下角低对比音质/音源角标：切入歌词或缩回 Dock 时通过 visibility 平滑隐去，避免频繁增删节点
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
        .visibility(
          this.currentTrack !== null && this.breakpoint === 'sm' && this.clampedPage() <= 0.4
            ? Visibility.Visible
            : Visibility.Hidden
        )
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
              .padding({ top: 8, bottom: 8 })
              .responseRegion({ x: 0, y: -6, width: '100%', height: 40 })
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
              .padding({ top: 8, bottom: 8 })
              .responseRegion({ x: 0, y: -6, width: '100%', height: 40 })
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
              .padding({ top: 8, bottom: 8 })
              .responseRegion({ x: 0, y: -6, width: '100%', height: 40 })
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

  /** 统一打开/收起播放队列抽屉，打开前重置状态。 */
  private setQueueDrawerOpen(open: boolean): void {
    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
      this.showQueuePanel = open;
    });
  }

  /** 统一打开/收起歌词设置抽屉。 */
  private setLyricDrawerOpen(open: boolean): void {
    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
      this.showLyricDrawer = open;
    });
  }

  /** 统一打开/收起歌曲更多操作底部抽屉，每次打开自动回到主菜单。 */
  private setActionDrawerOpen(open: boolean): void {
    if (open) {
      this.actionSubPage = 'root';
    }
    this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
      this.showActionDrawer = open;
    });
  }

  /** 操作抽屉一级菜单 ↔ 二级子页切换，使用临界阻尼弹簧平滑过渡。 */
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

  private buildDownloadStatesMap(): Record<string, string> {
    const out: Record<string, string> = {};
    const opts = this.displayedDownloadOptions();
    for (let i = 0; i < opts.length; i++) {
      out[opts[i].tier] = this.downloadStateForTier(opts[i].tier);
    }
    return out;
  }

  private wideHeroCoverSize(): number {
    const h = this.resolvedHostH();
    return Math.max(176, Math.min(264, Math.round(h * 0.31)));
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
  QualityBadgeBody(vis: QualityIconVisual) {
    Row() {
      Text(vis.badge)
        .fontSize(vis.fontSize)
        .fontWeight(FontWeight.Bold)
        .fontColor(vis.fgColor)
        .maxLines(1)
    }
    .constraintSize({ minWidth: 30 })
    .height(21)
    .padding({ left: 5.5, right: 5.5 })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(vis.bgColor)
    .borderRadius(6)
    .border({ width: 1.35, color: vis.borderColor })
  }

  @Builder
  QualityBadgeIcon() {
    // 不同音质档位使用独立徽章文字与深浅色自适应配色，未解析完成时展示声波占位图标
    if (this.currentSource === null) {
      SymbolGlyph($r('sys.symbol.waveform_circle'))
        .fontSize(22)
        .fontColor([this.npIconPrimary()])
    } else {
      this.QualityBadgeBody(this.currentQualityVisual())
    }
  }

  @Builder
  BottomActionIconBar() {
    // 播放页底部操作栏：音质 · 下载 · 添加到歌单 · 唤出操作抽屉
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

      Button({ type: ButtonType.Circle, stateEffect: true }) {
        SymbolGlyph($r('sys.symbol.dot_grid_1x2_circle'))
          .fontSize(22)
          .fontColor([this.showActionDrawer ? this.npAccent() : this.npIconPrimary()])
      }
      .width(44)
      .height(44)
      .backgroundColor(this.showActionDrawer ? this.npIconActiveBg() : Color.Transparent)
      .accessibilityText('更多操作')
      .onClick(() => {
        this.setActionDrawerOpen(true);
      })
    }
    .width('100%')
    .padding({ left: 22, right: 22 })
    .justifyContent(FlexAlign.SpaceBetween)
  }

  @Builder
  PlaybackControlsSection() {
    Column({ space: 14 }) {
      NowPlayingProgressBar({
        textPrimary: this.npTextPrimary(),
        textSecondary: this.npTextSecondary(),
        sliderTrackColor: this.npSliderTrack()
      })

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

  // ───────────────────────── 主渲染入口 ─────────────────────────

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (!(this.isClosedIdle && !this.showNowPlaying)) {
        // 深色纵深背景遮罩：绑定独立 cardOpacity 随卡片溶解同步清退，不拖尾遮暗底层页面
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#000000')
          .opacity((this.isDarkMode ? 0.44 : 0.24) * Math.max(0, Math.min(1, this.cardOpacity)))
          .hitTestBehavior(HitTestMode.None)

        // 以 Dock 播控区为起点与终点的可形变容器壳
        Stack({ alignContent: Alignment.TopStart }) {
          // 1. 静态下采样柔焦流光背景（替换全屏实时 .blur(90)，释放显存且保证文字可读性）
          NowPlayingBlurBackdrop({
            artworkUrl: this.coverLoadFailed ? '' : this.normalizedArtworkUrl(),
            isDarkMode: this.isDarkMode,
            haloColor: this.haloColor()
          })

          // 2. 内部宽度对齐缩放画布（任一抽屉展开时隔离底层焦点与无障碍焦点）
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
                        .padding({ top: 4, bottom: 4 })
                        .responseRegion({ x: 0, y: -6, width: '100%', height: 36 })
                        .bindMenu(this.ArtistPickerMenu(), {
                          systemMaterial: WhaleTheme.createThickMaterial()
                        })
                    } else {
                      Text(this.currentTrack?.artist ?? '')
                        .fontSize(12)
                        .fontColor(this.npTextSecondary())
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .padding({ top: 4, bottom: 4 })
                        .responseRegion({ x: 0, y: -6, width: '100%', height: 36 })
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
                Column() {
                  NowPlayingLyricsPanel({
                    lyricLines: this.lyricLines,
                    activeLyricIdx: this.activeLyricIdx,
                    lyricOffsetMs: this.lyricOffsetMs,
                    lyricSizeLevel: this.lyricSizeLevel,
                    showTranslation: this.showTranslation,
                    showLyricDrawer: this.showLyricDrawer,
                    isVisibleOnScreen: this.pageP >= 0.5,
                    textPrimary: this.npTextPrimary(),
                    textSecondary: this.npTextSecondary(),
                    textMuted: this.npTextMuted(),
                    iconPrimary: this.npIconPrimary(),
                    iconSoftBg: this.npIconSoftBg(),
                    iconActiveBg: this.npIconActiveBg(),
                    accentColor: this.npAccent(),
                    buttonMarginRight: 22,
                    buttonMarginBottom: 10,
                    onOpenSettings: () => {
                      this.setLyricDrawerOpen(true);
                    }
                  })
                }
                .width('100%')
                .height(
                  Math.max(
                    180,
                    (this.controlsCoverY() + this.CONTROLS_LYRICS_SHIFT) - 12 - (this.miniCoverY() + this.miniCoverSize() + 12)
                  )
                )
                .padding({ left: 16, right: 16 })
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

                // E. 封面主页底部 4 枚工具图标（音质 · 下载 · 加歌单 · 更多操作，整体上移）
                Column() {
                  this.BottomActionIconBar()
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
              // ── 宽屏（左右分栏：左侧按视口高度动态计算封面与播控，右侧大视野歌词不重复显示内联歌词）──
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
                        fixedSize: this.wideHeroCoverSize(),
                        radius: WhaleTheme.RADIUS_HERO_COVER,
                        placeholderIcon: $r('sys.symbol.music_fill'),
                        iconSize: 72,
                        withShadow: true,
                        placeholderBg: this.npIconSoftBg(),
                        placeholderTint: this.npTextMuted()
                      })
                    }
                    .accessibilityText('打开歌曲操作菜单')
                    .onClick(() => {
                      this.setActionDrawerOpen(true);
                    })
                    Blank().layoutWeight(1)
                    this.CoverTrackMetaRow()
                    this.PlaybackControlsSection()
                    this.BottomActionIconBar()
                  }
                  .layoutWeight(1)
                  .height('100%')
                  .padding({ bottom: this.bottomBarPadding() })

                  Column() {
                    NowPlayingLyricsPanel({
                      lyricLines: this.lyricLines,
                      activeLyricIdx: this.activeLyricIdx,
                      lyricOffsetMs: this.lyricOffsetMs,
                      lyricSizeLevel: this.lyricSizeLevel,
                      showTranslation: this.showTranslation,
                      showLyricDrawer: this.showLyricDrawer,
                      isVisibleOnScreen: true,
                      textPrimary: this.npTextPrimary(),
                      textSecondary: this.npTextSecondary(),
                      textMuted: this.npTextMuted(),
                      iconPrimary: this.npIconPrimary(),
                      iconSoftBg: this.npIconSoftBg(),
                      iconActiveBg: this.npIconActiveBg(),
                      accentColor: this.npAccent(),
                      buttonMarginRight: 8,
                      buttonMarginBottom: 8,
                      onOpenSettings: () => {
                        this.setLyricDrawerOpen(true);
                      }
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
          .accessibilityLevel(
            (this.showQueuePanel || this.showLyricDrawer || this.showActionDrawer)
              ? 'no-hide-descendants'
              : 'auto'
          )

          // 3. 窄屏共享专辑封面（直接从 Dock 小圆封面飞跃到居中大封面或歌词 46vp 封面）
          if (this.breakpoint === 'sm') {
            this.SharedCoverView()
          }

          // 4. 待播队列、歌词设置与更多操作底部抽屉：保持外层 Stack 常驻，避免关闭瞬间销毁容器吞掉子抽屉压回底部的退出转场
          Stack({ alignContent: Alignment.Bottom }) {
            if (this.showQueuePanel) {
              Column()
                .width('100%')
                .height('100%')
                .backgroundColor('#66000000')
                .accessibilityText('关闭播放队列')
                .transition(WhaleTheme.bottomDrawerScrimTransition())
                .onClick(() => {
                  this.setQueueDrawerOpen(false);
                })

              NowPlayingQueueDrawer({
                queue: this.queue,
                queueIndex: this.queueIndex,
                favoriteUids: this.favoriteUids,
                isDarkMode: this.isDarkMode,
                materialRev: this.materialRev,
                bottomSafeVp: this.bottomSafeVp,
                hostW: this.resolvedHostW(),
                hostH: this.resolvedHostH(),
                onClose: () => {
                  this.setQueueDrawerOpen(false);
                }
              })
            }

            if (this.showLyricDrawer) {
              Column()
                .width('100%')
                .height('100%')
                .backgroundColor('#66000000')
                .accessibilityText('关闭歌词设置')
                .transition(WhaleTheme.bottomDrawerScrimTransition())
                .onClick(() => {
                  this.setLyricDrawerOpen(false);
                })

              NowPlayingLyricSettingsDrawer({
                lyricSizeLevel: this.lyricSizeLevel,
                showTranslation: this.showTranslation,
                lyricOffsetMs: this.lyricOffsetMs,
                isDarkMode: this.isDarkMode,
                materialRev: this.materialRev,
                bottomSafeVp: this.bottomSafeVp,
                hostW: this.resolvedHostW(),
                onClose: () => {
                  this.setLyricDrawerOpen(false);
                }
              })
            }

            if (this.showActionDrawer) {
              Column()
                .width('100%')
                .height('100%')
                .backgroundColor('#66000000')
                .accessibilityText('关闭更多操作菜单')
                .transition(WhaleTheme.bottomDrawerScrimTransition())
                .onClick(() => {
                  this.setActionDrawerOpen(false);
                })

              NowPlayingActionDrawer({
                currentTrack: this.currentTrack,
                isLocalSource: this.currentSource?.is_local === true,
                artworkUrl: this.normalizedArtworkUrl(),
                parsedArtists: this.parsedTrackArtists(),
                customPlaylists: this.customPlaylists(),
                downloadOptions: this.displayedDownloadOptions(),
                qualityOptions: this.displayedQualityOptions(),
                currentQualityLabel: this.currentQualityDisplayLabel(),
                currentQualityId: this.currentSource?.quality_id ?? this.appSettings.preferred_quality,
                downloadSummary: this.downloadRowSummary(),
                highestTier: this.highestDownloadedTier() ?? '',
                downloadStates: this.buildDownloadStatesMap(),
                sleepTimerMode: this.sleepTimerMode,
                sleepTimerRemainSec: this.sleepTimerRemainSec,
                sleepTimerSelectedMin: this.sleepTimerSelectedMin,
                sleepTimerFinishTrack: this.sleepTimerFinishTrack,
                actionSubPage: $actionSubPage,
                isDarkMode: this.isDarkMode,
                materialRev: this.materialRev,
                bottomSafeVp: this.bottomSafeVp,
                hostW: this.resolvedHostW(),
                hostH: this.resolvedHostH(),
                onClose: () => {
                  this.setActionDrawerOpen(false);
                },
                onOpenArtist: (name?: string, id?: string) => {
                  this.openArtistPage(name, id, true);
                },
                onOpenAlbum: () => {
                  this.openAlbumPage(true);
                },
                onDownloadQuality: (tier: string, label: string) => {
                  this.downloadCurrentWithQuality(tier as AudioQuality, label);
                }
              })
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
        // 独立透明度轨道：移除整屏实时 .blur(cardBlur)，避免全屏容器离屏光栅化开销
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
    .visibility(this.isClosedIdle && !this.showNowPlaying ? Visibility.None : Visibility.Visible)
    .hitTestBehavior(this.isClosedIdle && !this.showNowPlaying ? HitTestMode.None : HitTestMode.Default)
  }
}
