import { Track } from '../bridge/WhaleCoreBridge';
import { TrackRow } from './TrackRow';

/**
 * 虚拟化歌单曲目状态模型：配合 `@ObjectLink` 在不重载 `LazyForEach` 数据源的前提下
 * 原位更新当前播放高亮、多选开关与勾选状态，消除长列表刷新造成的封面闪烁与卡顿。
 */
@Observed
export class TrackListEntry {
  track: Track;
  isActive: boolean;
  selectionMode: boolean;
  isSelected: boolean;
  showDivider: boolean;

  constructor(
    track: Track,
    isActive: boolean,
    selectionMode: boolean,
    isSelected: boolean,
    showDivider: boolean
  ) {
    this.track = track;
    this.isActive = isActive;
    this.selectionMode = selectionMode;
    this.isSelected = isSelected;
    this.showDivider = showDivider;
  }
}

/**
 * 面向 `ListItemGroup` + `LazyForEach` 的曲目列表数据源。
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

  /** 仅在列表筛选/排序/曲目集合变化时整批替换并触发重载通知。 */
  replaceAll(next: TrackListEntry[]): void {
    this.entries = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}

/**
 * 响应式单行曲目包装组件：直接绑定 `TrackListEntry` 属性以支持 O(1) 原位状态刷新。
 */
@Component
export struct ReactiveTrackRow {
  @ObjectLink entry: TrackListEntry;
  onToggleSelect?: () => void;
  onLongPress?: () => void;
  onRemoveFromPlaylist?: () => void;
  onPlay?: () => void;

  build() {
    TrackRow({
      track: this.entry.track,
      isActive: this.entry.isActive,
      selectionMode: this.entry.selectionMode,
      isSelected: this.entry.isSelected,
      showDivider: this.entry.showDivider,
      onToggleSelect: this.onToggleSelect,
      onLongPress: this.onLongPress,
      onRemoveFromPlaylist: this.onRemoveFromPlaylist,
      onPlay: this.onPlay
    })
  }
}
