import { Track } from '../bridge/WhaleCoreBridge';
import { TrackRow } from './TrackRow';

/**
 * 虚拟化歌单曲目状态模型：配合 `@ObjectLink` 在不重载 `LazyForEach` 数据源的前提下
 * 原位更新当前播放高亮、多选开关、勾选状态与收藏态，消除长列表刷新造成的封面闪烁与卡顿。
 */
@Observed
export class TrackListEntry {
  track: Track;
  isActive: boolean;
  selectionMode: boolean;
  isSelected: boolean;
  showDivider: boolean;
  isFavorite: boolean;

  constructor(
    track: Track,
    isActive: boolean,
    selectionMode: boolean,
    isSelected: boolean,
    showDivider: boolean,
    isFavorite: boolean = false
  ) {
    this.track = track;
    this.isActive = isActive;
    this.selectionMode = selectionMode;
    this.isSelected = isSelected;
    this.showDivider = showDivider;
    this.isFavorite = isFavorite;
  }
}

/**
 * 面向 `ListItemGroup` / `List` + `LazyForEach` 的曲目列表数据源，支持全量替换与细粒度删改通知。
 */
export class TrackListDataSource implements IDataSource {
  private entries: TrackListEntry[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.entries.length;
  }

  getData(index: number): TrackListEntry {
    return this.entries[index];
  }

  getAll(): TrackListEntry[] {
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

  notifyDataDelete(index: number): void {
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataDelete(index);
    }
  }

  notifyDataChange(index: number): void {
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataChange(index);
    }
  }

  /** 按 uid 集合细粒度删除条目并精准通知 `onDataDelete`，避免整表重载。 */
  removeByUids(uidSet: Set<string>): void {
    for (let i = this.entries.length - 1; i >= 0; i--) {
      if (uidSet.has(this.entries[i].track.uid)) {
        this.entries.splice(i, 1);
        this.notifyDataDelete(i);
      }
    }
    if (this.entries.length > 0) {
      const last = this.entries[this.entries.length - 1];
      if (last.showDivider) {
        last.showDivider = false;
      }
    }
  }

  /** 仅在列表筛选/排序/曲目集合变化时整批替换并触发重载通知。 */
  replaceAll(next: TrackListEntry[]): void {
    this.entries = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}

/**
 * 可复用响应式单行曲目包装组件：标注 `@Reusable` 配合 `LazyForEach` 节点池复用，
 * 直接绑定 `TrackListEntry` 属性以支持 O(1) 原位状态刷新。
 */
@Reusable
@Component
export struct ReactiveTrackRow {
  @ObjectLink entry: TrackListEntry;
  @Prop darkSurface: boolean = false;
  onToggleSelect?: () => void;
  onLongPress?: () => void;
  onRemoveFromPlaylist?: () => void;
  onPlay?: () => void;

  aboutToReuse(params: Record<string, Object>): void {
    // @ObjectLink entry 与 @Prop darkSurface 由 ArkUI 框架自动同步，禁止在 aboutToReuse 中重复赋值（@ObjectLink 无 setter 会抛出 TypeError）；
    // 仅刷新普通回调字段，防止复用节点保留旧条目的闭包。
    this.onToggleSelect = params['onToggleSelect'] as (() => void) | undefined;
    this.onLongPress = params['onLongPress'] as (() => void) | undefined;
    this.onRemoveFromPlaylist = params['onRemoveFromPlaylist'] as (() => void) | undefined;
    this.onPlay = params['onPlay'] as (() => void) | undefined;
  }

  build() {
    TrackRow({
      track: this.entry.track,
      isActive: this.entry.isActive,
      selectionMode: this.entry.selectionMode,
      isSelected: this.entry.isSelected,
      showDivider: this.entry.showDivider,
      isFavorite: this.entry.isFavorite,
      darkSurface: this.darkSurface,
      onToggleSelect: () => {
        if (this.onToggleSelect !== undefined) {
          this.onToggleSelect();
        }
      },
      onLongPress: () => {
        if (this.onLongPress !== undefined) {
          this.onLongPress();
        }
      },
      onRemoveFromPlaylist: this.onRemoveFromPlaylist !== undefined
        ? () => {
            if (this.onRemoveFromPlaylist !== undefined) {
              this.onRemoveFromPlaylist();
            }
          }
        : undefined,
      onPlay: () => {
        if (this.onPlay !== undefined) {
          this.onPlay();
        }
      }
    })
  }
}
