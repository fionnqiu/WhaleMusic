import { MusicSheet } from '../bridge/WhaleCoreBridge';

/**
 * 面向 `List` / `Grid` + `LazyForEach` 的通用歌单卡片数据源，避免横向推荐或长列表全量节点挂载。
 */
export class MusicSheetDataSource implements IDataSource {
  private items: MusicSheet[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): MusicSheet {
    return this.items[index];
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

  replaceAll(next: MusicSheet[]): void {
    this.items = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }
}
