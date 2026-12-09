import {
  curves,
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import {
  DownloadTask,
  LocalTrack,
  Playlist,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { SmoothCorner } from '../theme/SmoothCorner';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleStore } from '../state/WhaleStore';
import { HarmonyFilePicker } from '../storage/HarmonyFilePicker';
import { G2Artwork, G2Card } from '../components/G2Container';
import { EmptyStateView } from '../components/EmptyStateView';
import { MultiSelectBottomDock, MultiSelectTopPill } from '../components/MultiSelectBars';

export interface LocalDownloadsParam {
  initialTab?: number; // 0: 本地音频, 1: 下载列表
  title?: string;
  dedicated?: boolean;
}

@Observed
class LocalTrackEntry {
  track: LocalTrack;
  isActive: boolean;
  isFavorite: boolean;
  selectionMode: boolean;
  isSelected: boolean;
  showDivider: boolean;

  constructor(
    track: LocalTrack,
    isActive: boolean,
    isFavorite: boolean,
    selectionMode: boolean,
    isSelected: boolean,
    showDivider: boolean
  ) {
    this.track = track;
    this.isActive = isActive;
    this.isFavorite = isFavorite;
    this.selectionMode = selectionMode;
    this.isSelected = isSelected;
    this.showDivider = showDivider;
  }
}

class LocalTrackDataSource implements IDataSource {
  private entries: LocalTrackEntry[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.entries.length;
  }

  getData(index: number): LocalTrackEntry {
    return this.entries[index];
  }

  getAll(): LocalTrackEntry[] {
    return this.entries;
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

  replaceAll(next: LocalTrackEntry[]): void {
    this.entries = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}

@Reusable
@Component
struct ReactiveLocalTrackRow {
  @ObjectLink entry: LocalTrackEntry;
  onPlay?: () => void;
  onToggleSelect?: () => void;
  onLongPress?: () => void;
  onAddToQueue?: () => void;
  onToggleFavorite?: () => void;
  onAddToPlaylist?: (pl: Playlist) => void;
  onDeleteTrack?: () => void;

  @State private rowW: number = 0;
  @State private rowH: number = 0;

  aboutToReuse(params: Record<string, Object>): void {
    // @ObjectLink entry 由 ArkUI 自动同步，禁止在 aboutToReuse 中直接赋值；仅刷新普通回调引用。
    this.onPlay = params['onPlay'] as (() => void) | undefined;
    this.onToggleSelect = params['onToggleSelect'] as (() => void) | undefined;
    this.onLongPress = params['onLongPress'] as (() => void) | undefined;
    this.onAddToQueue = params['onAddToQueue'] as (() => void) | undefined;
    this.onToggleFavorite = params['onToggleFavorite'] as (() => void) | undefined;
    this.onAddToPlaylist = params['onAddToPlaylist'] as ((pl: Playlist) => void) | undefined;
    this.onDeleteTrack = params['onDeleteTrack'] as (() => void) | undefined;
  }

  private customPlaylists(): Playlist[] {
    const all = AppStorage.get<Playlist[]>('wm_playlists') ?? [];
    return all.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private isPlayingState(): boolean {
    return !this.entry.selectionMode && this.entry.isActive;
  }

  private isSelectedState(): boolean {
    return this.entry.selectionMode && this.entry.isSelected;
  }

  @Builder
  PlaylistSubMenu() {
    Menu() {
      ForEach(this.customPlaylists(), (pl: Playlist) => {
        MenuItem({ content: pl.name })
          .onClick(() => {
            if (this.onAddToPlaylist !== undefined) {
              this.onAddToPlaylist(pl);
            }
          })
      }, (pl: Playlist) => pl.id)
    }
  }

  @Builder
  LocalTrackContextMenu() {
    Menu() {
      MenuItem({ content: '立即播放' })
        .onClick(() => {
          if (this.onPlay !== undefined) {
            this.onPlay();
          }
        })
      MenuItem({ content: '添加到播放列表' })
        .onClick(() => {
          if (this.onAddToQueue !== undefined) {
            this.onAddToQueue();
          }
        })
      MenuItem({ content: this.entry.isFavorite ? '取消收藏' : '添加到「收藏」' })
        .onClick(() => {
          if (this.onToggleFavorite !== undefined) {
            this.onToggleFavorite();
          }
        })
      if (this.customPlaylists().length > 0) {
        MenuItem({ content: '添加到歌单', builder: (): void => this.PlaylistSubMenu() })
      }
      MenuItem({ content: '从本地移除' })
        .onClick(() => {
          if (this.onDeleteTrack !== undefined) {
            this.onDeleteTrack();
          }
        })
    }
  }

  build() {
    Column() {
      // 外层改用普通容器 + AccessibilityRoleType.BUTTON，避免与右侧收藏/菜单 Button 嵌套冲突
      Column() {
        Stack({ alignContent: Alignment.Start }) {
          Stack({ alignContent: Alignment.Center }) {
            Circle()
              .width(22)
              .height(22)
              .fill(this.entry.isSelected ? WhaleTheme.ACCENT_PRIMARY : Color.Transparent)
              .stroke(this.entry.isSelected ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY)
              .strokeWidth(1.6)
            if (this.entry.isSelected) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(12)
                .fontColor(['#FFFFFF'])
            }
          }
          .width(24)
          .height(24)
          .opacity(this.entry.selectionMode ? (this.entry.isSelected ? 1 : 0.78) : 0)
          .scale({
            x: this.entry.selectionMode ? (this.entry.isSelected ? 1.0 : 0.92) : 0.5,
            y: this.entry.selectionMode ? (this.entry.isSelected ? 1.0 : 0.92) : 0.5
          })
          .translate({ x: this.entry.selectionMode ? 2 : -14 })
          .animation({ curve: curves.springMotion(0.34, 0.96) })
          .hitTestBehavior(HitTestMode.None)

          Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
            G2Artwork({
              imageUrl: '',
              fixedSize: WhaleTheme.THUMB_SM,
              radius: WhaleTheme.RADIUS_ARTWORK,
              placeholderIcon: $r('sys.symbol.music_fill'),
              iconSize: 20
            })

            Column({ space: WhaleTheme.GAP_TEXT_V }) {
              Text(this.entry.track.title)
                .fontSize(WhaleTheme.BODY_M)
                .fontWeight((this.isPlayingState() || this.isSelectedState()) ? FontWeight.Bold : FontWeight.Medium)
                .fontColor((this.isPlayingState() || this.isSelectedState()) ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_PRIMARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(
                this.entry.track.album
                  ? `${this.entry.track.artist} · ${this.entry.track.album} · ${this.entry.track.format.toUpperCase()}`
                  : `${this.entry.track.artist} · ${this.entry.track.format.toUpperCase()} · ${WhaleTheme.formatBytes(this.entry.track.file_size)}`
              )
                .fontSize(WhaleTheme.BODY_S)
                .fontColor(WhaleTheme.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            .padding({ right: this.entry.selectionMode ? 48 : 0 })
            .animation({ curve: curves.springMotion(0.34, 0.96) })

            Row({ space: 2 }) {
              Text(WhaleTheme.formatDurationSec(this.entry.track.duration_sec))
                .fontSize(WhaleTheme.CAPTION_L)
                .fontColor(WhaleTheme.TEXT_MUTED)
                .margin({ right: 2 })

              Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                SymbolGlyph(this.entry.isFavorite ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
                  .fontSize(17)
                  .fontColor([this.entry.isFavorite ? WhaleTheme.ACCENT_ROSE : WhaleTheme.TEXT_SECONDARY])
              }
              .width(WhaleTheme.TOUCH_MIN)
              .height(WhaleTheme.TOUCH_MIN)
              .accessibilityText(this.entry.isFavorite ? '取消收藏' : '收藏')
              .onClick(() => {
                if (this.onToggleFavorite !== undefined) {
                  this.onToggleFavorite();
                }
              })

              Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                SymbolGlyph($r('sys.symbol.ellipsis_circle'))
                  .fontSize(18)
                  .fontColor([WhaleTheme.TEXT_SECONDARY])
              }
              .width(WhaleTheme.TOUCH_MIN)
              .height(WhaleTheme.TOUCH_MIN)
              .accessibilityText('更多操作')
              .bindMenu(this.LocalTrackContextMenu(), {
                placement: Placement.BottomRight,
                offset: { x: -4, y: 2 },
                systemMaterial: WhaleTheme.createThickMaterial()
              })
            }
            .opacity(this.entry.selectionMode ? 0 : 1)
            .scale({ x: this.entry.selectionMode ? 0.72 : 1, y: this.entry.selectionMode ? 0.72 : 1 })
            .animation({ duration: 180, curve: Curve.EaseOut })
            .hitTestBehavior(this.entry.selectionMode ? HitTestMode.None : HitTestMode.Default)
          }
          .width('100%')
          .constraintSize({ minHeight: WhaleTheme.LIST_ROW_MEDIA - 16 })
          .translate({ x: this.entry.selectionMode ? 32 : 0 })
          .animation({ curve: curves.springMotion(0.34, 0.96) })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 10, right: 6, top: 8, bottom: 8 })
      .backgroundColor(
        (this.isSelectedState() || this.isPlayingState())
          ? WhaleTheme.ACCENT_SOFT
          : Color.Transparent
      )
      .border(
        this.isSelectedState()
          ? { width: 0.8, color: WhaleTheme.TRACK_SELECTED_BORDER }
          : { width: 0, color: Color.Transparent }
      )
      .borderRadius(WhaleTheme.RADIUS_MD)
      .clipShape(SmoothCorner.createClipShape(this.rowW, this.rowH, WhaleTheme.RADIUS_MD))
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = typeof newVal.width === 'number' ? newVal.width : 0;
        const h = typeof newVal.height === 'number' ? newVal.height : 0;
        if (w > 0 && h > 0 && (Math.abs(w - this.rowW) > 0.5 || Math.abs(h - this.rowH) > 0.5)) {
          this.rowW = w;
          this.rowH = h;
        }
      })
      .animation({ duration: 180, curve: Curve.EaseOut })
      .accessibilityRole(AccessibilityRoleType.BUTTON)
      .accessibilityGroup(true)
      .accessibilityText(`${this.entry.track.title}，${this.entry.track.artist}`)
      .onClick(() => {
        if (this.entry.selectionMode) {
          if (this.onToggleSelect !== undefined) {
            this.onToggleSelect();
          }
          return;
        }
        if (this.onPlay !== undefined) {
          this.onPlay();
        }
      })
      .gesture(
        LongPressGesture({ repeat: false, duration: 400 })
          .onAction(() => {
            if (this.onLongPress !== undefined) {
              this.onLongPress();
            }
          })
      )

      if (this.entry.showDivider) {
        Divider()
          .color(WhaleTheme.DIVIDER)
          .strokeWidth(0.5)
          .margin({ left: this.entry.selectionMode ? 102 : 70, right: 10 })
          .opacity((this.isSelectedState() || this.isPlayingState()) ? 0 : 1)
          .animation({ curve: curves.springMotion(0.34, 0.96) })
      }
    }
    .width('100%')
  }
}

@Observed
class DownloadTaskEntry {
  task: DownloadTask;
  isActive: boolean;
  isFavorite: boolean;
  selectionMode: boolean;
  isSelected: boolean;
  showDivider: boolean;

  constructor(
    task: DownloadTask,
    isActive: boolean,
    isFavorite: boolean,
    selectionMode: boolean,
    isSelected: boolean,
    showDivider: boolean
  ) {
    this.task = task;
    this.isActive = isActive;
    this.isFavorite = isFavorite;
    this.selectionMode = selectionMode;
    this.isSelected = isSelected;
    this.showDivider = showDivider;
  }
}

class DownloadTaskDataSource implements IDataSource {
  private entries: DownloadTaskEntry[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.entries.length;
  }

  getData(index: number): DownloadTaskEntry {
    return this.entries[index];
  }

  getAll(): DownloadTaskEntry[] {
    return this.entries;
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

  replaceAll(next: DownloadTaskEntry[]): void {
    this.entries = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}

@Reusable
@Component
struct ReactiveDownloadRow {
  @ObjectLink entry: DownloadTaskEntry;
  onPlay?: () => void;
  onToggleSelect?: () => void;
  onLongPress?: () => void;
  onAddToQueue?: () => void;
  onToggleFavorite?: () => void;
  onAddToPlaylist?: (pl: Playlist) => void;
  onPauseTask?: () => void;
  onResumeTask?: () => void;
  onCancelTask?: () => void;
  onDeleteTask?: () => void;

  @State private rowW: number = 0;
  @State private rowH: number = 0;

  aboutToReuse(params: Record<string, Object>): void {
    // @ObjectLink entry 由 ArkUI 自动同步，禁止在 aboutToReuse 中直接赋值；仅刷新普通回调引用。
    this.onPlay = params['onPlay'] as (() => void) | undefined;
    this.onToggleSelect = params['onToggleSelect'] as (() => void) | undefined;
    this.onLongPress = params['onLongPress'] as (() => void) | undefined;
    this.onAddToQueue = params['onAddToQueue'] as (() => void) | undefined;
    this.onToggleFavorite = params['onToggleFavorite'] as (() => void) | undefined;
    this.onAddToPlaylist = params['onAddToPlaylist'] as ((pl: Playlist) => void) | undefined;
    this.onPauseTask = params['onPauseTask'] as (() => void) | undefined;
    this.onResumeTask = params['onResumeTask'] as (() => void) | undefined;
    this.onCancelTask = params['onCancelTask'] as (() => void) | undefined;
    this.onDeleteTask = params['onDeleteTask'] as (() => void) | undefined;
  }

  private customPlaylists(): Playlist[] {
    const all = AppStorage.get<Playlist[]>('wm_playlists') ?? [];
    return all.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private isPlayingState(): boolean {
    return !this.entry.selectionMode && this.entry.isActive;
  }

  private isSelectedState(): boolean {
    return this.entry.selectionMode && this.entry.isSelected;
  }

  private progressPercent(task: DownloadTask): number {
    if (task.state === 'completed') {
      return 100;
    }
    const total = task.total_bytes ?? 0;
    if (total <= 0) {
      return 0;
    }
    return Math.min(100, Math.round((task.received_bytes / total) * 100));
  }

  private stateLabel(state: string): string {
    switch (state) {
      case 'pending':
        return '等待中';
      case 'downloading':
        return '下载中';
      case 'paused':
        return '已暂停';
      case 'completed':
        return '已下载';
      case 'failed':
        return '下载失败';
      case 'cancelled':
        return '已取消';
      default:
        return state;
    }
  }

  private stateColor(state: string): ResourceColor {
    switch (state) {
      case 'completed':
        return WhaleTheme.ACCENT_EMERALD;
      case 'downloading':
        return WhaleTheme.ACCENT_PRIMARY;
      case 'paused':
        return WhaleTheme.BADGE_WARN_TEXT;
      case 'failed':
      case 'cancelled':
        return WhaleTheme.ACCENT_ROSE;
      default:
        return WhaleTheme.TEXT_SECONDARY;
    }
  }

  private downloadSubtitle(task: DownloadTask): string {
    const parts: string[] = [task.artist];
    if (task.album && task.album.trim().length > 0) {
      parts.push(task.album.trim());
    }
    parts.push(WhaleTheme.qualityShortBadge(task.quality));
    if (task.state !== 'completed') {
      parts.push(this.stateLabel(task.state));
    }
    return parts.join(' · ');
  }

  @Builder
  PlaylistSubMenu() {
    Menu() {
      ForEach(this.customPlaylists(), (pl: Playlist) => {
        MenuItem({ content: pl.name })
          .onClick(() => {
            if (this.onAddToPlaylist !== undefined) {
              this.onAddToPlaylist(pl);
            }
          })
      }, (pl: Playlist) => pl.id)
    }
  }

  @Builder
  DownloadContextMenu() {
    Menu() {
      if (this.entry.task.state === 'completed') {
        MenuItem({ content: '立即播放' })
          .onClick(() => {
            if (this.onPlay !== undefined) {
              this.onPlay();
            }
          })
        MenuItem({ content: '添加到播放列表' })
          .onClick(() => {
            if (this.onAddToQueue !== undefined) {
              this.onAddToQueue();
            }
          })
      } else if (this.entry.task.state === 'downloading' || this.entry.task.state === 'pending') {
        MenuItem({ content: '暂停下载' })
          .onClick(() => {
            if (this.onPauseTask !== undefined) {
              this.onPauseTask();
            }
          })
        MenuItem({ content: '取消下载' })
          .onClick(() => {
            if (this.onCancelTask !== undefined) {
              this.onCancelTask();
            }
          })
      } else if (this.entry.task.state === 'paused') {
        MenuItem({ content: '继续下载' })
          .onClick(() => {
            if (this.onResumeTask !== undefined) {
              this.onResumeTask();
            }
          })
        MenuItem({ content: '取消下载' })
          .onClick(() => {
            if (this.onCancelTask !== undefined) {
              this.onCancelTask();
            }
          })
      } else if (this.entry.task.state === 'failed' || this.entry.task.state === 'cancelled') {
        MenuItem({ content: '重新下载' })
          .onClick(() => {
            if (this.onResumeTask !== undefined) {
              this.onResumeTask();
            }
          })
      }

      MenuItem({ content: this.entry.isFavorite ? '取消收藏' : '添加到「收藏」' })
        .onClick(() => {
          if (this.onToggleFavorite !== undefined) {
            this.onToggleFavorite();
          }
        })
      if (this.customPlaylists().length > 0) {
        MenuItem({ content: '添加到歌单', builder: (): void => this.PlaylistSubMenu() })
      }
      MenuItem({ content: this.entry.task.state === 'completed' ? '删除下载' : '删除记录' })
        .onClick(() => {
          if (this.onDeleteTask !== undefined) {
            this.onDeleteTask();
          }
        })
    }
  }

  build() {
    Column() {
      Column() {
        Stack({ alignContent: Alignment.Start }) {
          Stack({ alignContent: Alignment.Center }) {
            Circle()
              .width(22)
              .height(22)
              .fill(this.entry.isSelected ? WhaleTheme.ACCENT_PRIMARY : Color.Transparent)
              .stroke(this.entry.isSelected ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY)
              .strokeWidth(1.6)
            if (this.entry.isSelected) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize(12)
                .fontColor(['#FFFFFF'])
            }
          }
          .width(24)
          .height(24)
          .opacity(this.entry.selectionMode ? (this.entry.isSelected ? 1 : 0.78) : 0)
          .scale({
            x: this.entry.selectionMode ? (this.entry.isSelected ? 1.0 : 0.92) : 0.5,
            y: this.entry.selectionMode ? (this.entry.isSelected ? 1.0 : 0.92) : 0.5
          })
          .translate({ x: this.entry.selectionMode ? 2 : -14 })
          .animation({ curve: curves.springMotion(0.34, 0.96) })
          .hitTestBehavior(HitTestMode.None)

          Column({ space: 8 }) {
            Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
              G2Artwork({
                imageUrl: this.entry.task.artwork_url ?? '',
                fixedSize: WhaleTheme.THUMB_SM,
                radius: WhaleTheme.RADIUS_ARTWORK,
                iconSize: 20
              })

              Column({ space: WhaleTheme.GAP_TEXT_V }) {
                Text(this.entry.task.title)
                  .fontSize(WhaleTheme.BODY_M)
                  .fontWeight((this.isPlayingState() || this.isSelectedState()) ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor((this.isPlayingState() || this.isSelectedState()) ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_PRIMARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })

                Text(this.downloadSubtitle(this.entry.task))
                  .fontSize(WhaleTheme.BODY_S)
                  .fontColor(this.entry.task.state === 'failed' ? WhaleTheme.ACCENT_ROSE : WhaleTheme.TEXT_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              .padding({ right: this.entry.selectionMode ? 48 : 0 })
              .animation({ curve: curves.springMotion(0.34, 0.96) })

              Row({ space: 2 }) {
                if (this.entry.task.state === 'completed') {
                  Text(WhaleTheme.formatDurationSec(this.entry.task.duration_sec))
                    .fontSize(WhaleTheme.CAPTION_L)
                    .fontColor(WhaleTheme.TEXT_MUTED)
                    .margin({ right: 2 })

                  Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                    SymbolGlyph(this.entry.isFavorite ? $r('sys.symbol.heart_fill') : $r('sys.symbol.heart'))
                      .fontSize(17)
                      .fontColor([this.entry.isFavorite ? WhaleTheme.ACCENT_ROSE : WhaleTheme.TEXT_SECONDARY])
                  }
                  .width(WhaleTheme.TOUCH_MIN)
                  .height(WhaleTheme.TOUCH_MIN)
                  .accessibilityText(this.entry.isFavorite ? '取消收藏' : '收藏')
                  .onClick(() => {
                    if (this.onToggleFavorite !== undefined) {
                      this.onToggleFavorite();
                    }
                  })
                } else if (this.entry.task.state === 'downloading' || this.entry.task.state === 'pending') {
                  Button('暂停')
                    .height(WhaleTheme.TOUCH_MIN)
                    .padding({ left: 12, right: 12 })
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)
                    .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(() => {
                      if (this.onPauseTask !== undefined) {
                        this.onPauseTask();
                      }
                    })
                } else if (this.entry.task.state === 'paused' || this.entry.task.state === 'failed') {
                  Button(this.entry.task.state === 'failed' ? '重试' : '继续')
                    .height(WhaleTheme.TOUCH_MIN)
                    .padding({ left: 12, right: 12 })
                    .fontSize(WhaleTheme.BODY_S)
                    .fontColor(WhaleTheme.BUTTON_PRIMARY_FG)
                    .backgroundColor(WhaleTheme.BUTTON_PRIMARY_BG)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(() => {
                      if (this.onResumeTask !== undefined) {
                        this.onResumeTask();
                      }
                    })
                }

                Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                  SymbolGlyph($r('sys.symbol.ellipsis_circle'))
                    .fontSize(18)
                    .fontColor([WhaleTheme.TEXT_SECONDARY])
                }
                .width(WhaleTheme.TOUCH_MIN)
                .height(WhaleTheme.TOUCH_MIN)
                .accessibilityText('更多操作')
                .bindMenu(this.DownloadContextMenu(), {
                  placement: Placement.BottomRight,
                  offset: { x: -4, y: 2 },
                  systemMaterial: WhaleTheme.createThickMaterial()
                })
              }
              .opacity(this.entry.selectionMode ? 0 : 1)
              .scale({ x: this.entry.selectionMode ? 0.72 : 1, y: this.entry.selectionMode ? 0.72 : 1 })
              .animation({ duration: 180, curve: Curve.EaseOut })
              .hitTestBehavior(this.entry.selectionMode ? HitTestMode.None : HitTestMode.Default)
            }
            .width('100%')
            .constraintSize({ minHeight: WhaleTheme.LIST_ROW_MEDIA - 16 })

            if (
              this.entry.task.state === 'downloading'
              || this.entry.task.state === 'pending'
              || this.entry.task.state === 'paused'
            ) {
              Progress({ value: this.progressPercent(this.entry.task), total: 100, type: ProgressType.Linear })
                .width('100%')
                .height(3)
                .color(this.stateColor(this.entry.task.state))
                .backgroundColor(WhaleTheme.DIVIDER)
            }
          }
          .width('100%')
          .translate({ x: this.entry.selectionMode ? 32 : 0 })
          .animation({ curve: curves.springMotion(0.34, 0.96) })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 10, right: 6, top: 8, bottom: 8 })
      .backgroundColor(
        (this.isSelectedState() || this.isPlayingState())
          ? WhaleTheme.ACCENT_SOFT
          : Color.Transparent
      )
      .border(
        this.isSelectedState()
          ? { width: 0.8, color: WhaleTheme.TRACK_SELECTED_BORDER }
          : { width: 0, color: Color.Transparent }
      )
      .borderRadius(WhaleTheme.RADIUS_MD)
      .clipShape(SmoothCorner.createClipShape(this.rowW, this.rowH, WhaleTheme.RADIUS_MD))
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = typeof newVal.width === 'number' ? newVal.width : 0;
        const h = typeof newVal.height === 'number' ? newVal.height : 0;
        if (w > 0 && h > 0 && (Math.abs(w - this.rowW) > 0.5 || Math.abs(h - this.rowH) > 0.5)) {
          this.rowW = w;
          this.rowH = h;
        }
      })
      .animation({ duration: 180, curve: Curve.EaseOut })
      .accessibilityRole(AccessibilityRoleType.BUTTON)
      .accessibilityGroup(true)
      .accessibilityText(`${this.entry.task.title}，${this.entry.task.artist}`)
      .onClick(() => {
        if (this.entry.selectionMode) {
          if (this.onToggleSelect !== undefined) {
            this.onToggleSelect();
          }
          return;
        }
        if (this.onPlay !== undefined) {
          this.onPlay();
        }
      })
      .gesture(
        LongPressGesture({ repeat: false, duration: 400 })
          .onAction(() => {
            if (this.onLongPress !== undefined) {
              this.onLongPress();
            }
          })
      )

      if (this.entry.showDivider) {
        Divider()
          .color(WhaleTheme.DIVIDER)
          .strokeWidth(0.5)
          .margin({ left: this.entry.selectionMode ? 102 : 70, right: 10 })
          .opacity((this.isSelectedState() || this.isPlayingState()) ? 0 : 1)
          .animation({ curve: curves.springMotion(0.34, 0.96) })
      }
    }
    .width('100%')
  }
}

/**
 * 「本地」/「下载」独立二级页面（支持从「我的」单行四入口分别直达）：
 * - 支持单曲播放、加播放列表、红心收藏、添加到自建歌单、本地移除/删除下载；
 * - 仅由长按歌曲行进入多选态，联动主 Dock 收起并执行批量收藏/加队列/加歌单/删除。
 */
@Component
export struct LocalDownloadsView {
  @Prop initialTab: number = 0;
  @Prop dedicated: boolean = false;

  @StorageProp('wm_localTracks') @Watch('onLocalTracksChanged') localTracks: LocalTrack[] = [];
  @StorageProp('wm_downloads') @Watch('onDownloadsChanged') downloads: DownloadTask[] = [];
  @StorageProp('wm_cacheBytes') cacheBytes: number = 0;
  @StorageProp('wm_currentTrack') @Watch('onCurrentTrackChanged') currentTrack: Track | null = null;
  @StorageProp('wm_favoriteUids') @Watch('onFavoriteUidsChanged') favoriteUids: string[] = [];
  @StorageProp('wm_exitSelectionTick') @Watch('onExitSelectionTick') exitSelectionTick: number = 0;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;

  @StorageLink('wm_localDownloadsTab') activeTab: number = 0;
  @StorageProp('wm_localImportTrigger') @Watch('onImportTriggerChanged') importTrigger: number = 0;
  @State @Watch('onTabIndexesChanged') tabIndexes: number[] = [0];
  @State private scanning: boolean = false;
  @State private selectionMode: boolean = false;
  @State private selectedIds: string[] = [];
  @State private multiSelectOverlayMounted: boolean = false;
  @State private multiSelectBarP: number = 0;

  private lastImportTrigger: number = 0;
  private selectionRevealTimerId: number = -1;
  private selectionUnmountTimerId: number = -1;
  private localDataSource: LocalTrackDataSource = new LocalTrackDataSource();
  private downloadDataSource: DownloadTaskDataSource = new DownloadTaskDataSource();

  @State private topSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '本地音频' },
      { text: '下载列表' }
    ] as ItemRestriction<SegmentButtonTextItem>,
    multiply: false,
    fontColor: WhaleTheme.TEXT_SECONDARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: WhaleTheme.SURFACE_CARD,
    selectedBackgroundColor: WhaleTheme.ACCENT_PRIMARY
  });

  aboutToAppear(): void {
    this.activeTab = this.initialTab === 1 ? 1 : 0;
    this.tabIndexes = [this.activeTab];
    this.lastImportTrigger = this.importTrigger;
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', false);
    this.rebuildLocalDataSource();
    this.rebuildDownloadDataSource();
  }

  aboutToDisappear(): void {
    if (this.selectionRevealTimerId >= 0) {
      clearTimeout(this.selectionRevealTimerId);
      this.selectionRevealTimerId = -1;
    }
    if (this.selectionUnmountTimerId >= 0) {
      clearTimeout(this.selectionUnmountTimerId);
      this.selectionUnmountTimerId = -1;
    }
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', false);
  }

  onExitSelectionTick(): void {
    if (this.selectionMode) {
      this.exitSelectionMode();
    }
  }

  onLocalTracksChanged(): void {
    if (this.selectionMode && this.activeTab === 0) {
      const validIds = new Set<string>(this.localTracks.map((l: LocalTrack) => l.id));
      this.selectedIds = this.selectedIds.filter((id: string) => validIds.has(id));
    }
    this.rebuildLocalDataSource();
  }

  onDownloadsChanged(): void {
    if (this.selectionMode && this.activeTab === 1) {
      const validIds = new Set<string>(this.downloads.map((d: DownloadTask) => d.id));
      this.selectedIds = this.selectedIds.filter((id: string) => validIds.has(id));
    }
    // 若任务 ID 列表一致则 O(1) 原位更新 DownloadTaskEntry，避免字节进度跳动引起列表重建
    const entries = this.downloadDataSource.getAll();
    if (entries.length === this.downloads.length) {
      let sameOrder = true;
      for (let i = 0; i < this.downloads.length; i++) {
        if (entries[i].task.id !== this.downloads[i].id) {
          sameOrder = false;
          break;
        }
      }
      if (sameOrder) {
        const curRawId = this.currentTrack?.raw_id ?? '';
        const curUid = this.currentTrack?.uid ?? '';
        const favSet = new Set<string>(this.favoriteUids);
        const pickedSet = new Set<string>(this.selectedIds);
        for (let i = 0; i < this.downloads.length; i++) {
          const t = this.downloads[i];
          const fp = t.final_path ?? '';
          entries[i].task = t;
          entries[i].isActive = (fp.length > 0 && curRawId === fp) || (curUid.length > 0 && curUid === t.track_uid);
          entries[i].isFavorite = favSet.has(t.track_uid) || favSet.has(`download:${t.id}`);
          entries[i].selectionMode = this.selectionMode;
          entries[i].isSelected = pickedSet.has(t.id);
        }
        return;
      }
    }
    this.rebuildDownloadDataSource();
  }

  onCurrentTrackChanged(): void {
    this.syncEntryStates();
  }

  onFavoriteUidsChanged(): void {
    this.syncEntryStates();
  }

  private syncEntryStates(): void {
    const curRawId = this.currentTrack?.raw_id ?? '';
    const curUid = this.currentTrack?.uid ?? '';
    const favSet = new Set<string>(this.favoriteUids);
    const pickedSet = new Set<string>(this.selectedIds);

    const localEntries = this.localDataSource.getAll();
    for (let i = 0; i < localEntries.length; i++) {
      const item = localEntries[i].track;
      const localUid = `local:${item.id}`;
      localEntries[i].isActive = (curRawId.length > 0 && curRawId === item.file_path) || curUid === localUid;
      localEntries[i].isFavorite = favSet.has(localUid);
      localEntries[i].selectionMode = this.selectionMode;
      localEntries[i].isSelected = pickedSet.has(item.id);
    }

    const dlEntries = this.downloadDataSource.getAll();
    for (let i = 0; i < dlEntries.length; i++) {
      const task = dlEntries[i].task;
      const fp = task.final_path ?? '';
      dlEntries[i].isActive = (fp.length > 0 && curRawId === fp) || (curUid.length > 0 && curUid === task.track_uid);
      dlEntries[i].isFavorite = favSet.has(task.track_uid) || favSet.has(`download:${task.id}`);
      dlEntries[i].selectionMode = this.selectionMode;
      dlEntries[i].isSelected = pickedSet.has(task.id);
    }
  }

  private rebuildLocalDataSource(): void {
    const curRawId = this.currentTrack?.raw_id ?? '';
    const curUid = this.currentTrack?.uid ?? '';
    const favSet = new Set<string>(this.favoriteUids);
    const pickedSet = new Set<string>(this.selectedIds);
    const entries = this.localTracks.map((local: LocalTrack, idx: number) => {
      const localUid = `local:${local.id}`;
      const isActive = (curRawId.length > 0 && curRawId === local.file_path) || curUid === localUid;
      return new LocalTrackEntry(
        local,
        isActive,
        favSet.has(localUid),
        this.selectionMode,
        pickedSet.has(local.id),
        idx < this.localTracks.length - 1
      );
    });
    this.localDataSource.replaceAll(entries);
  }

  private rebuildDownloadDataSource(): void {
    const curRawId = this.currentTrack?.raw_id ?? '';
    const curUid = this.currentTrack?.uid ?? '';
    const favSet = new Set<string>(this.favoriteUids);
    const pickedSet = new Set<string>(this.selectedIds);
    const entries = this.downloads.map((task: DownloadTask, idx: number) => {
      const fp = task.final_path ?? '';
      const isActive = (fp.length > 0 && curRawId === fp) || (curUid.length > 0 && curUid === task.track_uid);
      const isFav = favSet.has(task.track_uid) || favSet.has(`download:${task.id}`);
      return new DownloadTaskEntry(
        task,
        isActive,
        isFav,
        this.selectionMode,
        pickedSet.has(task.id),
        idx < this.downloads.length - 1
      );
    });
    this.downloadDataSource.replaceAll(entries);
  }

  onImportTriggerChanged(): void {
    if (this.importTrigger !== this.lastImportTrigger) {
      this.lastImportTrigger = this.importTrigger;
      this.handlePickDocumentAudio();
    }
  }

  onTabIndexesChanged(): void {
    if (this.tabIndexes.length > 0 && this.tabIndexes[0] !== this.activeTab) {
      if (this.selectionMode) {
        this.exitSelectionMode();
      }
      const next = this.tabIndexes[0];
      this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
        this.activeTab = next;
      });
    }
  }

  private scheduleMultiSelectBarReveal(): void {
    if (this.selectionUnmountTimerId >= 0) {
      clearTimeout(this.selectionUnmountTimerId);
      this.selectionUnmountTimerId = -1;
    }
    if (this.selectionRevealTimerId >= 0) {
      clearTimeout(this.selectionRevealTimerId);
    }
    // 三阶段入场：列表向右平移 -> 主 Dock 收起 -> 115ms 后多选操作栏弹性浮起
    this.selectionRevealTimerId = setTimeout(() => {
      this.selectionRevealTimerId = -1;
      if (!this.selectionMode) {
        return;
      }
      if (!this.multiSelectOverlayMounted) {
        this.multiSelectBarP = 0;
        this.multiSelectOverlayMounted = true;
      } else {
        this.getUIContext().animateTo({ curve: curves.springMotion(0.46, 0.96) }, () => {
          this.multiSelectBarP = 1;
        });
      }
    }, 115);
  }

  private enterSelectionMode(itemId: string): void {
    if (!this.selectionMode) {
      this.selectionMode = true;
      this.selectedIds = [itemId];
      this.syncEntryStates();
      AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', true);
      this.scheduleMultiSelectBarReveal();
    } else {
      this.toggleItemSelected(itemId);
    }
  }

  private toggleItemSelected(itemId: string): void {
    const idx = this.selectedIds.indexOf(itemId);
    if (idx === -1) {
      this.selectedIds = this.selectedIds.concat([itemId]);
    } else {
      this.selectedIds = this.selectedIds.filter((id: string) => id !== itemId);
    }
    this.syncEntryStates();
  }

  private toggleSelectAll(): void {
    if (this.activeTab === 0) {
      if (this.localTracks.length === 0) {
        return;
      }
      this.selectedIds = this.selectedIds.length >= this.localTracks.length
        ? []
        : this.localTracks.map((l: LocalTrack) => l.id);
    } else {
      if (this.downloads.length === 0) {
        return;
      }
      this.selectedIds = this.selectedIds.length >= this.downloads.length
        ? []
        : this.downloads.map((d: DownloadTask) => d.id);
    }
    this.syncEntryStates();
  }

  private exitSelectionMode(): void {
    if (this.selectionRevealTimerId >= 0) {
      clearTimeout(this.selectionRevealTimerId);
      this.selectionRevealTimerId = -1;
    }
    this.selectionMode = false;
    this.selectedIds = [];
    this.syncEntryStates();
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', false);
    this.getUIContext().animateTo({ curve: curves.springMotion(0.34, 1.0) }, () => {
      this.multiSelectBarP = 0;
    });
    if (this.selectionUnmountTimerId >= 0) {
      clearTimeout(this.selectionUnmountTimerId);
    }
    this.selectionUnmountTimerId = setTimeout(() => {
      this.selectionUnmountTimerId = -1;
      if (!this.selectionMode) {
        this.multiSelectOverlayMounted = false;
      }
    }, 340);
  }

  private localToTrack(item: LocalTrack): Track {
    return {
      uid: `local:${item.id}`,
      plugin_id: 'local',
      raw_id: item.file_path,
      title: item.title,
      artist: item.artist,
      album: item.album,
      duration_sec: item.duration_sec,
      extra_json: '{}'
    };
  }

  private downloadTaskToLocalTrack(task: DownloadTask): Track {
    return {
      uid: `download:${task.id}`,
      plugin_id: 'local',
      raw_id: task.final_path ?? '',
      title: task.title,
      artist: task.artist,
      album: task.album,
      duration_sec: task.duration_sec,
      artwork_url: task.artwork_url,
      extra_json: '{}'
    };
  }

  /**
   * 为下载任务解析可用于收藏/加歌单/加队列的标准 Track：
   * 优先查询 SQLite `tracks` 表中的原始在线 Track（使红心状态与在线页同步，播放时内核仍自动命中本地已下载文件），
   * 若未命中则回退到本地下载映射 Track。
   */
  private async resolveDownloadActionTrack(task: DownloadTask): Promise<Track> {
    if (task.track_uid && task.track_uid.trim().length > 0) {
      try {
        const stored = await WhaleCoreBridge.getTrack(task.track_uid);
        if (stored !== null) {
          return stored;
        }
      } catch (_err) {
        // 回退至本地映射
      }
    }
    return this.downloadTaskToLocalTrack(task);
  }

  private async handlePickDocumentAudio(): Promise<void> {
    if (this.scanning) {
      return;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    this.scanning = true;
    try {
      const stagedDir = await HarmonyFilePicker.pickDocumentAudioAndStage(ctx, filesDir);
      if (stagedDir === null) {
        return;
      }
      const scanned = await WhaleCoreBridge.scanLocalDirectory(stagedDir);
      await WhaleStore.get().refreshLocalTracks();
      WhaleStore.get().showSuccess(`已从文件管理导入并入库 ${scanned.length} 首`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.scanning = false;
    }
  }

  private playDownloadedTask(task: DownloadTask): void {
    if (!task.final_path || task.final_path.length === 0) {
      if (task.state === 'failed' && task.error_msg) {
        WhaleStore.get().showError(task.error_msg);
      } else {
        WhaleStore.get().showToast('该歌曲尚未下载完成');
      }
      return;
    }
    const track = this.downloadTaskToLocalTrack(task);
    const playableAll = this.downloads
      .filter((d: DownloadTask) => d.state === 'completed' && (d.final_path ?? '').length > 0)
      .map((d: DownloadTask): Track => this.downloadTaskToLocalTrack(d));
    WhaleStore.get().playTrack(track, playableAll.length > 0 ? playableAll : [track]);
  }

  private async addTrackToQueue(track: Track): Promise<void> {
    const added = WhaleStore.get().addTracksToQueue([track]);
    WhaleStore.get().showSuccess(added > 0 ? `已添加到播放列表：${track.title}` : '该歌曲已在播放列表中');
  }

  private async toggleTrackFavorite(track: Track): Promise<void> {
    const added = await WhaleStore.get().toggleFavorite(track);
    WhaleStore.get().showSuccess(added ? '已添加到「收藏」' : '已从「收藏」移除');
  }

  private async addTrackToPlaylist(track: Track, pl: Playlist): Promise<void> {
    try {
      await WhaleCoreBridge.addTracksToPlaylist(pl.id, [track]);
      WhaleStore.get().refreshPlaylists();
      WhaleStore.get().showSuccess(`已添加到歌单「${pl.name}」`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async confirmRemoveLocalTrack(item: LocalTrack): Promise<void> {
    try {
      const cancelColor = '#64748B';
      const keepColor = this.isDarkMode ? '#3B9EFF' : '#0A66FF';
      const res = await this.getUIContext().getPromptAction().showDialog({
        title: '从本地移除',
        message: `确定要移除「${item.title}」吗？可选择仅移除列表记录，或同时删除本地音频文件。`,
        buttons: [
          { text: '取消', color: cancelColor },
          { text: '仅移除记录', color: keepColor },
          { text: '同时删除文件', color: '#EF4444' }
        ]
      });
      if (res.index !== 1 && res.index !== 2) {
        return;
      }
      const deleteFile = res.index === 2;
      await WhaleCoreBridge.removeLocalTrack(item.file_path, deleteFile);
      await WhaleStore.get().refreshLocalTracks();
      WhaleStore.get().showSuccess(deleteFile ? `已删除本地文件：${item.title}` : `已从本地列表移除：${item.title}`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async confirmDeleteDownloadTask(task: DownloadTask): Promise<void> {
    try {
      const cancelColor = '#64748B';
      const keepColor = this.isDarkMode ? '#3B9EFF' : '#0A66FF';
      if (task.state === 'completed') {
        const res = await this.getUIContext().getPromptAction().showDialog({
          title: '删除下载',
          message: `确定要删除「${task.title}」吗？可选择仅删除下载记录，或同时删除本地音频文件。`,
          buttons: [
            { text: '取消', color: cancelColor },
            { text: '仅删除记录', color: keepColor },
            { text: '删除记录与文件', color: '#EF4444' }
          ]
        });
        if (res.index !== 1 && res.index !== 2) {
          return;
        }
        const deleteFile = res.index === 2;
        await WhaleCoreBridge.deleteDownloadTask(task.id, deleteFile);
        await WhaleStore.get().refreshDownloads();
        if (deleteFile) {
          await WhaleStore.get().refreshLocalTracks();
        }
        WhaleStore.get().showSuccess(deleteFile ? `已删除下载与文件：${task.title}` : `已删除下载记录：${task.title}`);
      } else {
        const res = await this.getUIContext().getPromptAction().showDialog({
          title: '删除下载记录',
          message: `确定删除「${task.title}」的下载任务及临时缓存吗？`,
          buttons: [
            { text: '取消', color: cancelColor },
            { text: '删除', color: '#EF4444' }
          ]
        });
        if (res.index !== 1) {
          return;
        }
        await WhaleCoreBridge.deleteDownloadTask(task.id, true);
        await WhaleStore.get().refreshDownloads();
        WhaleStore.get().showSuccess(`已删除任务：${task.title}`);
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async collectSelectedActionTracks(): Promise<Track[]> {
    const picked = new Set<string>(this.selectedIds);
    if (this.activeTab === 0) {
      return this.localTracks
        .filter((l: LocalTrack) => picked.has(l.id))
        .map((l: LocalTrack) => this.localToTrack(l));
    }
    const selectedTasks = this.downloads.filter((d: DownloadTask) => picked.has(d.id));
    const resolved: Track[] = [];
    for (let i = 0; i < selectedTasks.length; i++) {
      resolved.push(await this.resolveDownloadActionTrack(selectedTasks[i]));
    }
    return resolved;
  }

  private async batchFavoriteSelected(): Promise<void> {
    const tracks = await this.collectSelectedActionTracks();
    if (tracks.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    try {
      const added = await WhaleCoreBridge.addFavoritesBatch(tracks);
      await WhaleStore.get().refreshFavorites();
      WhaleStore.get().showSuccess(`已收藏 ${added} 首歌曲`);
      this.exitSelectionMode();
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async batchAddSelectedToQueue(): Promise<void> {
    const tracks = await this.collectSelectedActionTracks();
    if (tracks.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    const added = WhaleStore.get().addTracksToQueue(tracks);
    WhaleStore.get().showSuccess(added > 0 ? `已添加 ${added} 首歌曲到播放列表` : '所选歌曲已在播放列表中');
    this.exitSelectionMode();
  }

  private async batchAddSelectedToPlaylist(pl: Playlist): Promise<void> {
    const tracks = await this.collectSelectedActionTracks();
    if (tracks.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    try {
      await WhaleCoreBridge.addTracksToPlaylist(pl.id, tracks);
      WhaleStore.get().refreshPlaylists();
      WhaleStore.get().showSuccess(`已添加 ${tracks.length} 首歌曲到歌单「${pl.name}」`);
      this.exitSelectionMode();
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async batchDeleteSelected(): Promise<void> {
    if (this.selectedIds.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    const picked = new Set<string>(this.selectedIds);
    const cancelColor = '#64748B';
    const keepColor = this.isDarkMode ? '#3B9EFF' : '#0A66FF';

    try {
      if (this.activeTab === 0) {
        const items = this.localTracks.filter((l: LocalTrack) => picked.has(l.id));
        const res = await this.getUIContext().getPromptAction().showDialog({
          title: '批量移除本地音频',
          message: `确定要移除已选的 ${items.length} 首本地音频吗？`,
          buttons: [
            { text: '取消', color: cancelColor },
            { text: '仅移除记录', color: keepColor },
            { text: '同时删除文件', color: '#EF4444' }
          ]
        });
        if (res.index !== 1 && res.index !== 2) {
          return;
        }
        const deleteFile = res.index === 2;
        for (let i = 0; i < items.length; i++) {
          await WhaleCoreBridge.removeLocalTrack(items[i].file_path, deleteFile);
        }
        await WhaleStore.get().refreshLocalTracks();
        WhaleStore.get().showSuccess(deleteFile ? `已删除 ${items.length} 首本地文件` : `已移除 ${items.length} 首本地记录`);
        this.exitSelectionMode();
      } else {
        const items = this.downloads.filter((d: DownloadTask) => picked.has(d.id));
        const hasCompleted = items.some((d: DownloadTask) => d.state === 'completed');
        let deleteFile = true;
        if (hasCompleted) {
          const res = await this.getUIContext().getPromptAction().showDialog({
            title: '批量删除下载',
            message: `确定要删除已选的 ${items.length} 项下载任务吗？`,
            buttons: [
              { text: '取消', color: cancelColor },
              { text: '仅删除记录', color: keepColor },
              { text: '删除记录与文件', color: '#EF4444' }
            ]
          });
          if (res.index !== 1 && res.index !== 2) {
            return;
          }
          deleteFile = res.index === 2;
        } else {
          const res = await this.getUIContext().getPromptAction().showDialog({
            title: '批量删除记录',
            message: `确定要删除已选的 ${items.length} 项未完成下载任务及临时缓存吗？`,
            buttons: [
              { text: '取消', color: cancelColor },
              { text: '删除', color: '#EF4444' }
            ]
          });
          if (res.index !== 1) {
            return;
          }
        }
        for (let i = 0; i < items.length; i++) {
          await WhaleCoreBridge.deleteDownloadTask(items[i].id, deleteFile);
        }
        await WhaleStore.get().refreshDownloads();
        if (deleteFile) {
          await WhaleStore.get().refreshLocalTracks();
        }
        WhaleStore.get().showSuccess(`已删除 ${items.length} 项下载任务`);
        this.exitSelectionMode();
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private customPlaylists(): Playlist[] {
    const all = AppStorage.get<Playlist[]>('wm_playlists') ?? [];
    return all.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private currentTotalCount(): number {
    return this.activeTab === 0 ? this.localTracks.length : this.downloads.length;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column({ space: WhaleTheme.GAP_CARD }) {
        // 独立「本地」/「下载」模式隐藏顶部 SegmentButton，仅在聚合路由时展示切换
        if (!this.dedicated) {
          Column() {
            SegmentButton({
              options: this.topSegmentOptions,
              selectedIndexes: $tabIndexes,
              enableStateAnimation: true
            })
          }
          .width('100%')
          .padding({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint),
            top: WhaleTheme.contentTopInset(this.topSafeVp)
          })
        }

        if (this.activeTab === 0) {
          List({ space: WhaleTheme.GAP_CARD }) {
            if (this.dedicated) {
              ListItem() {
                Column().height(Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 4)
              }
            }
            if (this.localTracks.length === 0) {
              ListItem() {
                G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                  EmptyStateView({
                    icon: $r('sys.symbol.folder_fill'),
                    title: '暂无本地音频',
                    subtitle: '点击右上角「+」按钮从文件管理导入本地歌曲',
                    actionTitle: '导入本地音频',
                    onAction: () => {
                      this.handlePickDocumentAudio();
                    }
                  })
                }
              }
            } else {
              ListItemGroup() {
                LazyForEach(this.localDataSource, (entry: LocalTrackEntry, idx: number) => {
                  ListItem() {
                    Column() {
                      ReactiveLocalTrackRow({
                        entry: entry,
                        onPlay: () => {
                          WhaleStore.get().playLocalTrack(entry.track, this.localTracks);
                        },
                        onToggleSelect: () => {
                          this.toggleItemSelected(entry.track.id);
                        },
                        onLongPress: () => {
                          this.enterSelectionMode(entry.track.id);
                        },
                        onAddToQueue: () => {
                          this.addTrackToQueue(this.localToTrack(entry.track));
                        },
                        onToggleFavorite: () => {
                          this.toggleTrackFavorite(this.localToTrack(entry.track));
                        },
                        onAddToPlaylist: (pl: Playlist) => {
                          this.addTrackToPlaylist(this.localToTrack(entry.track), pl);
                        },
                        onDeleteTrack: () => {
                          this.confirmRemoveLocalTrack(entry.track);
                        }
                      })
                    }
                    .width('100%')
                    .padding({ left: 4, right: 4 })
                    .backgroundColor(WhaleTheme.SURFACE_CARD)
                    .borderRadius({
                      topLeft: idx === 0 ? WhaleTheme.RADIUS_MD : 0,
                      topRight: idx === 0 ? WhaleTheme.RADIUS_MD : 0,
                      bottomLeft: idx === this.localTracks.length - 1 ? WhaleTheme.RADIUS_MD : 0,
                      bottomRight: idx === this.localTracks.length - 1 ? WhaleTheme.RADIUS_MD : 0
                    })
                  }
                }, (entry: LocalTrackEntry) => entry.track.id)
              }
            }

            ListItem() {
              Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: 960 })
          .layoutWeight(1)
          .cachedCount(6)
          .padding({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint)
          })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        } else {
          Column({ space: WhaleTheme.GAP_MD }) {
            Row() {
              Text(`共 ${this.downloads.length} 首 · 缓存 ${WhaleTheme.formatBytes(this.cacheBytes)}`)
                .fontSize(WhaleTheme.BODY_S)
                .fontColor(WhaleTheme.TEXT_SECONDARY)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
            .width('100%')
            .padding({
              left: WhaleTheme.pageMargin(this.breakpoint),
              right: WhaleTheme.pageMargin(this.breakpoint),
              top: this.dedicated ? Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 4 : 0
            })

            if (this.downloads.length === 0) {
              Column() {
                G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                  EmptyStateView({
                    icon: $r('sys.symbol.circle_and_arrow_down'),
                    title: '暂无下载任务',
                    subtitle: '在任意歌曲或歌单点击下载后，将在此展示封面、时长与下载进度'
                  })
                }
              }
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint)
              })
              .layoutWeight(1)
              .justifyContent(FlexAlign.Center)
            } else {
              List({ space: WhaleTheme.GAP_CARD }) {
                ListItemGroup() {
                  LazyForEach(this.downloadDataSource, (entry: DownloadTaskEntry, idx: number) => {
                    ListItem() {
                      Column() {
                        ReactiveDownloadRow({
                          entry: entry,
                          onPlay: () => {
                            this.playDownloadedTask(entry.task);
                          },
                          onToggleSelect: () => {
                            this.toggleItemSelected(entry.task.id);
                          },
                          onLongPress: () => {
                            this.enterSelectionMode(entry.task.id);
                          },
                          onAddToQueue: async () => {
                            const t = await this.resolveDownloadActionTrack(entry.task);
                            await this.addTrackToQueue(t);
                          },
                          onToggleFavorite: async () => {
                            const t = await this.resolveDownloadActionTrack(entry.task);
                            await this.toggleTrackFavorite(t);
                          },
                          onAddToPlaylist: async (pl: Playlist) => {
                            const t = await this.resolveDownloadActionTrack(entry.task);
                            await this.addTrackToPlaylist(t, pl);
                          },
                          onPauseTask: async () => {
                            try {
                              await WhaleCoreBridge.pauseDownload(entry.task.id);
                              WhaleStore.get().refreshDownloads();
                            } catch (err) {
                              WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                            }
                          },
                          onResumeTask: async () => {
                            try {
                              await WhaleCoreBridge.resumeDownload(entry.task.id);
                              WhaleStore.get().refreshDownloads();
                              if (entry.task.state === 'failed') {
                                WhaleStore.get().showToast(`正在重试：${entry.task.title}`);
                              }
                            } catch (err) {
                              WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                            }
                          },
                          onCancelTask: async () => {
                            try {
                              await WhaleCoreBridge.cancelDownload(entry.task.id);
                              WhaleStore.get().refreshDownloads();
                            } catch (err) {
                              WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                            }
                          },
                          onDeleteTask: () => {
                            this.confirmDeleteDownloadTask(entry.task);
                          }
                        })
                      }
                      .width('100%')
                      .padding({ left: 4, right: 4 })
                      .backgroundColor(WhaleTheme.SURFACE_CARD)
                      .borderRadius({
                        topLeft: idx === 0 ? WhaleTheme.RADIUS_MD : 0,
                        topRight: idx === 0 ? WhaleTheme.RADIUS_MD : 0,
                        bottomLeft: idx === this.downloads.length - 1 ? WhaleTheme.RADIUS_MD : 0,
                        bottomRight: idx === this.downloads.length - 1 ? WhaleTheme.RADIUS_MD : 0
                      })
                    }
                  }, (entry: DownloadTaskEntry) => entry.task.id)
                }

                ListItem() {
                  Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
                }
              }
              .width('100%')
              .constraintSize({ maxWidth: 960 })
              .layoutWeight(1)
              .cachedCount(6)
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint)
              })
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
            }
          }
          .width('100%')
          .layoutWeight(1)
        }
      }
      .width('100%')
      .height('100%')

      if (this.multiSelectOverlayMounted) {
        Column() {
          MultiSelectTopPill({
            selectedCount: this.selectedIds.length,
            totalCount: this.currentTotalCount(),
            topSafeVp: this.topSafeVp,
            breakpoint: this.breakpoint,
            onExit: () => {
              this.exitSelectionMode();
            },
            onToggleSelectAll: () => {
              this.toggleSelectAll();
            }
          })
            .opacity(Math.max(0, Math.min(1, this.multiSelectBarP * 1.15)))
            .translate({ y: (1 - this.multiSelectBarP) * -22 })
            .scale({
              x: 0.92 + 0.08 * this.multiSelectBarP,
              y: 0.92 + 0.08 * this.multiSelectBarP
            })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Start)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent)

        Column() {
          MultiSelectBottomDock({
            selectedCount: this.selectedIds.length,
            isFavoritesPage: false,
            isCustomPlaylist: true,
            showDownloadAction: false,
            bottomSafeVp: this.bottomSafeVp,
            breakpoint: this.breakpoint,
            customPlaylists: this.customPlaylists(),
            onBatchFavorite: () => {
              this.batchFavoriteSelected();
            },
            onBatchAddToQueue: () => {
              this.batchAddSelectedToQueue();
            },
            onBatchAddToPlaylist: (pl: Playlist) => {
              this.batchAddSelectedToPlaylist(pl);
            },
            onBatchRemoveFromPlaylist: () => {
              this.batchDeleteSelected();
            }
          })
            .opacity(Math.max(0, Math.min(1, this.multiSelectBarP * 1.15)))
            .translate({ y: (1 - this.multiSelectBarP) * 58 })
            .scale({
              x: 0.76 + 0.24 * this.multiSelectBarP,
              y: 0.76 + 0.24 * this.multiSelectBarP
            })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(this.selectionMode ? HitTestMode.Transparent : HitTestMode.None)
        .onAppear(() => {
          if (this.selectionMode && this.multiSelectBarP < 1) {
            this.getUIContext().animateTo({ curve: curves.springMotion(0.46, 0.96) }, () => {
              this.multiSelectBarP = 1;
            });
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WhaleTheme.PAGE_BG)
  }
}
