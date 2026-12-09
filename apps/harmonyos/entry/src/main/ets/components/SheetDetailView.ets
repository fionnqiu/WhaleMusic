import { curves } from '@kit.ArkUI';
import { AudioQuality, MusicSheet, Playlist, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { PlaylistSortMode, WhaleStore } from '../state/WhaleStore';
import { ReactiveTrackRow, TrackListDataSource, TrackListEntry } from './TrackListDataSource';
import { isBuiltinPlatformId, PlatformLogo } from './PlatformLogo';
import { G2Artwork, G2Card } from './G2Container';
import { EmptyStateView } from './EmptyStateView';
import { MultiSelectBottomDock, MultiSelectTopPill } from './MultiSelectBars';

export interface SheetNavParam {
  pluginId: string;
  title: string;
  coverUrl?: string;
  extraJson: string;
  isTopList: boolean;
  detailKind?: 'sheet' | 'topList' | 'album' | 'artist';
  preloadedSheet?: MusicSheet;
  fromNowPlaying?: boolean;
  // 标记是否从播放页底部操作抽屉跳转进入，返回时直接恢复至播放页操作面板
  fromActionDrawer?: boolean;
}

/**
 * 歌单 / 专辑 / 歌手详情页（HarmonyOS 7 沉浸光感 + G2 连续圆角重设计）：
 * - 顶部留白配合 `HdsNavDestination` 的 `IMMERSIVE_GRADIENT_BLUR` 标题栏实现内容无缝透出；
 * - 头部信息卡使用 G2 卡片 + 水平封面/元信息排布 + 44vp 双胶囊主操作按钮；
 * - 曲目支持响应式单列/双列展示，多选态采用底部悬浮 `REGULAR` 沉浸操作栏。
 */
@Component
export struct SheetDetailView {
  @Prop param: SheetNavParam = {
    pluginId: '',
    title: '',
    extraJson: '{}',
    isTopList: false
  };
  @State private sheet: MusicSheet | null = null;
  @State private loading: boolean = true;
  @State private loadFailed: boolean = false;
  @State private selectionMode: boolean = false;
  @State private selectedUids: string[] = [];
  // 多选操作栏延迟浮起进度（0 = 收起在底部缩略态；1 = 放大上浮就位）
  @State private multiSelectOverlayMounted: boolean = false;
  @State private multiSelectBarP: number = 0;
  @State private sortMode: PlaylistSortMode = 'default';
  @State private filterQuery: string = '';
  @State private visibleTracks: Track[] = [];
  @StorageProp('wm_currentTrack') @Watch('onCurrentTrackChanged') currentTrack: Track | null = null;
  @StorageProp('wm_playlists') @Watch('onPlaylistsChanged') playlists: Playlist[] = [];
  @StorageProp('wm_favorites') favorites: Track[] = [];
  @StorageProp('wm_favoriteUids') @Watch('onFavoritesChanged') favoriteUids: string[] = [];
  @StorageProp('wm_exitSelectionTick') @Watch('onExitSelectionTick') exitSelectionTick: number = 0;
  @StorageProp('wm_sheetFilterQuery') @Watch('onExternalFilterChanged') externalFilterQuery: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  private trackDataSource: TrackListDataSource = new TrackListDataSource();
  private entriesByUid: Map<string, TrackListEntry[]> = new Map();
  private lastActiveUid: string = '';
  private lastFavoriteSet: Set<string> = new Set();
  private selectionRevealTimerId: number = -1;
  private selectionUnmountTimerId: number = -1;

  private sortStorageKey(): string {
    if (this.param.pluginId === 'library') {
      const rawId = (this.param.preloadedSheet?.raw_id ?? '').trim();
      return `library:${rawId.length > 0 ? rawId : this.param.title}`;
    }
    return `${this.param.pluginId}:${this.param.detailKind ?? 'sheet'}:${this.param.extraJson}`;
  }

  aboutToAppear(): void {
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', false);
    this.sortMode = WhaleStore.get().getPlaylistSortMode(this.sortStorageKey());
    this.filterQuery = this.externalFilterQuery;
    this.loadDetail();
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

  private async loadDetail(): Promise<void> {
    // 本地自建歌单使用虚拟 pluginId `'library'`，禁止回落请求内置平台接口。
    if (this.param.pluginId === 'library') {
      const preloaded = this.param.preloadedSheet;
      if (preloaded !== undefined) {
        try {
          const freshTracks = await WhaleCoreBridge.getPlaylistTracks(preloaded.raw_id);
          // 自定义/导入歌单详情页头图同样以最上方（第一首）有效歌曲封面优先
          const topCover = freshTracks.find((t: Track) => (t.artwork_url ?? '').trim().length > 0)?.artwork_url;
          this.sheet = {
            plugin_id: preloaded.plugin_id,
            raw_id: preloaded.raw_id,
            title: preloaded.title,
            cover_url: topCover ?? preloaded.cover_url,
            tracks: freshTracks,
            extra_json: preloaded.extra_json
          };
        } catch (_err) {
          this.sheet = preloaded;
        }
      } else {
        this.sheet = {
          plugin_id: 'library',
          raw_id: '',
          title: this.param.title,
          cover_url: this.param.coverUrl,
          tracks: [],
          extra_json: this.param.extraJson
        };
      }
      this.rebuildVisibleTracks();
      this.loading = false;
      this.loadFailed = false;
      return;
    }

    if (this.param.preloadedSheet !== undefined && this.param.preloadedSheet.tracks.length > 0) {
      this.sheet = this.param.preloadedSheet;
      this.rebuildVisibleTracks();
      this.loading = false;
      return;
    }

    const isCloudSheetDetail = (this.param.detailKind ?? 'sheet') === 'sheet' && isBuiltinPlatformId(this.param.pluginId);
    if (isCloudSheetDetail) {
      const cachedDetail = WhaleStore.get().getCachedCloudSheetDetail(this.param.pluginId, this.param.extraJson);
      if (cachedDetail !== null) {
        this.sheet = cachedDetail;
        this.rebuildVisibleTracks();
        this.loading = false;
        this.loadFailed = false;
        return;
      }
    }

    this.loading = true;
    this.loadFailed = false;
    try {
      let result: MusicSheet;
      if (this.param.detailKind === 'album') {
        result = await WhaleCoreBridge.getAlbumInfo(this.param.pluginId, this.param.extraJson, 1);
      } else if (this.param.detailKind === 'artist') {
        result = await WhaleCoreBridge.getArtistWorks(this.param.pluginId, this.param.extraJson, 1);
      } else if (this.param.detailKind === 'topList' || this.param.isTopList) {
        result = await WhaleCoreBridge.getTopListDetail(this.param.pluginId, this.param.extraJson, 1);
      } else {
        result = await WhaleCoreBridge.getMusicSheetInfo(this.param.pluginId, this.param.extraJson, 1);
      }
      this.sheet = result;
      if (isCloudSheetDetail) {
        WhaleStore.get().saveCachedCloudSheetDetail(this.param.pluginId, '', this.param.extraJson, result);
      }
      this.rebuildVisibleTracks();
    } catch (err) {
      this.loadFailed = true;
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.loading = false;
    }
  }

  private tracks(): Track[] {
    return this.sheet !== null ? this.sheet.tracks : [];
  }

  private computeVisibleTracks(): Track[] {
    const raw = this.tracks();
    const q = this.filterQuery.trim().toLowerCase();
    const filtered = q.length > 0
      ? raw.filter((t: Track) =>
          t.title.toLowerCase().includes(q)
          || t.artist.toLowerCase().includes(q)
          || (t.album ?? '').toLowerCase().includes(q)
        )
      : raw.slice();
    if (this.sortMode === 'title') {
      filtered.sort((a: Track, b: Track) => a.title.localeCompare(b.title, 'zh-CN'));
    } else if (this.sortMode === 'artist') {
      filtered.sort((a: Track, b: Track) => a.artist.localeCompare(b.artist, 'zh-CN'));
    } else if (this.sortMode === 'reverse') {
      filtered.reverse();
    }
    return filtered;
  }

  /** 仅在歌单加载、搜索筛选或排序变更时重建虚拟化列表数据源。 */
  private rebuildVisibleTracks(): void {
    const list = this.computeVisibleTracks();
    this.visibleTracks = list;
    const nextMap = new Map<string, TrackListEntry[]>();
    const activeUid = this.currentTrack?.uid ?? '';
    const picked = new Set<string>(this.selectedUids);
    const favSet = new Set<string>(this.favoriteUids);
    this.lastActiveUid = activeUid;
    this.lastFavoriteSet = favSet;
    const entries: TrackListEntry[] = [];
    for (let i = 0; i < list.length; i++) {
      const t = list[i];
      const entry = new TrackListEntry(
        t,
        activeUid === t.uid,
        this.selectionMode,
        picked.has(t.uid),
        i < list.length - 1,
        favSet.has(t.uid)
      );
      entries.push(entry);
      const bucket = nextMap.get(t.uid);
      if (bucket !== undefined) {
        bucket.push(entry);
      } else {
        nextMap.set(t.uid, [entry]);
      }
    }
    this.entriesByUid = nextMap;
    this.trackDataSource.replaceAll(entries);
  }

  private setUidSelected(uid: string, selected: boolean): void {
    const list = this.entriesByUid.get(uid);
    if (list !== undefined) {
      for (let i = 0; i < list.length; i++) {
        list[i].isSelected = selected;
      }
    }
  }

  /** 全量同步多选态（仅在进入/退出多选或全选时调用）。 */
  private syncAllSelectionStates(): void {
    const picked = new Set<string>(this.selectedUids);
    this.entriesByUid.forEach((list: TrackListEntry[], uid: string) => {
      const sel = picked.has(uid);
      for (let i = 0; i < list.length; i++) {
        list[i].selectionMode = this.selectionMode;
        list[i].isSelected = sel;
      }
    });
  }

  /** O(1) 差量更新当前播放曲目高亮。 */
  onCurrentTrackChanged(): void {
    const nextUid = this.currentTrack?.uid ?? '';
    if (this.lastActiveUid === nextUid) {
      return;
    }
    if (this.lastActiveUid.length > 0) {
      const prevList = this.entriesByUid.get(this.lastActiveUid);
      if (prevList !== undefined) {
        for (let i = 0; i < prevList.length; i++) {
          prevList[i].isActive = false;
        }
      }
    }
    if (nextUid.length > 0) {
      const nextList = this.entriesByUid.get(nextUid);
      if (nextList !== undefined) {
        for (let i = 0; i < nextList.length; i++) {
          nextList[i].isActive = true;
        }
      }
    }
    this.lastActiveUid = nextUid;
  }

  /** O(1) 差量更新收藏心形状态，避免收藏单曲时全表刷新。 */
  onFavoritesChanged(): void {
    const nextSet = new Set<string>(this.favoriteUids);
    this.lastFavoriteSet.forEach((uid: string) => {
      if (!nextSet.has(uid)) {
        const list = this.entriesByUid.get(uid);
        if (list !== undefined) {
          for (let i = 0; i < list.length; i++) {
            list[i].isFavorite = false;
          }
        }
      }
    });
    nextSet.forEach((uid: string) => {
      if (!this.lastFavoriteSet.has(uid)) {
        const list = this.entriesByUid.get(uid);
        if (list !== undefined) {
          for (let i = 0; i < list.length; i++) {
            list[i].isFavorite = true;
          }
        }
      }
    });
    this.lastFavoriteSet = nextSet;
  }

  onPlaylistsChanged(): void {
    // 仅自建歌单在外部增删曲目时同步刷新列表。
    if (this.param.pluginId === 'library' && (this.sheet?.raw_id ?? '').length > 0 && !this.loading) {
      this.loadDetail();
    }
  }

  onExternalFilterChanged(): void {
    if (this.filterQuery !== this.externalFilterQuery) {
      this.filterQuery = this.externalFilterQuery;
      this.rebuildVisibleTracks();
    }
  }

  private customPlaylists(): Playlist[] {
    return this.playlists.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private isCustomPlaylist(): boolean {
    return this.param.pluginId === 'library' && (this.sheet?.raw_id ?? '').length > 0;
  }

  private trackListSidePadding(): number {
    return Math.max(6, WhaleTheme.pageMargin(this.breakpoint) - 10);
  }

  onExitSelectionTick(): void {
    if (this.selectionMode) {
      this.exitSelectionMode();
    }
  }

  /** 调度多选操作栏第三阶段入场：在歌曲列表右移与主 Dock 开始缩下后（115ms）从下方缓慢放大浮起。 */
  private scheduleMultiSelectBarReveal(): void {
    if (this.selectionUnmountTimerId >= 0) {
      clearTimeout(this.selectionUnmountTimerId);
      this.selectionUnmountTimerId = -1;
    }
    if (this.selectionRevealTimerId >= 0) {
      clearTimeout(this.selectionRevealTimerId);
      this.selectionRevealTimerId = -1;
    }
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

  private enterSelectionMode(track: Track): void {
    if (!this.selectionMode) {
      this.selectionMode = true;
      this.selectedUids = [track.uid];
      this.syncAllSelectionStates();
      AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', true);
      this.scheduleMultiSelectBarReveal();
    } else {
      this.toggleTrackSelected(track.uid);
    }
  }

  private startSelectionMode(): void {
    if (this.tracks().length === 0) {
      return;
    }
    this.selectionMode = true;
    this.selectedUids = [];
    this.syncAllSelectionStates();
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', true);
    this.scheduleMultiSelectBarReveal();
  }

  private toggleTrackSelected(uid: string): void {
    const idx = this.selectedUids.indexOf(uid);
    if (idx === -1) {
      this.selectedUids = this.selectedUids.concat([uid]);
      this.setUidSelected(uid, true);
    } else {
      this.selectedUids = this.selectedUids.filter((u: string) => u !== uid);
      this.setUidSelected(uid, false);
    }
  }

  private toggleSelectAll(): void {
    const list = this.visibleTracks;
    if (list.length === 0) {
      return;
    }
    if (this.selectedUids.length >= list.length) {
      this.selectedUids = [];
    } else {
      this.selectedUids = list.map((t: Track) => t.uid);
    }
    this.syncAllSelectionStates();
  }

  private exitSelectionMode(): void {
    if (this.selectionRevealTimerId >= 0) {
      clearTimeout(this.selectionRevealTimerId);
      this.selectionRevealTimerId = -1;
    }
    this.selectionMode = false;
    this.selectedUids = [];
    this.syncAllSelectionStates();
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

  private selectedTracks(): Track[] {
    const picked = new Set<string>(this.selectedUids);
    return this.tracks().filter((t: Track) => picked.has(t.uid));
  }

  /** 立即乐观更新 UI 并后台单事务异步落库，避免多选收藏逐首 await 引起卡顿。 */
  private batchFavoriteSelected(): void {
    const list = this.selectedTracks();
    if (list.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    this.exitSelectionMode();
    const addedCount = WhaleStore.get().addFavoritesInBackground(list);
    WhaleStore.get().showSuccess(
      addedCount > 0 ? `已收藏 ${addedCount} 首歌曲` : '所选歌曲均已在「收藏」中'
    );
  }

  private batchAddSelectedToQueue(): void {
    const list = this.selectedTracks();
    if (list.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    this.exitSelectionMode();
    const added = WhaleStore.get().addTracksToQueue(list);
    WhaleStore.get().showSuccess(
      added > 0 ? `已将 ${added} 首歌曲添加到播放列表` : '所选歌曲均已在播放列表中'
    );
  }

  /** 从当前自建歌单批量移除所选曲目（乐观更新列表与封面，后台同步落库）。 */
  private batchRemoveSelectedFromPlaylist(): void {
    if (!this.isCustomPlaylist() || this.sheet === null) {
      return;
    }
    const list = this.selectedTracks();
    if (list.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    const uids = list.map((t: Track) => t.uid);
    this.exitSelectionMode();
    this.applyPlaylistTracksRemoval(uids, `已从歌单移除 ${uids.length} 首歌曲`);
  }

  private removeSingleTrackFromPlaylist(track: Track): void {
    if (!this.isCustomPlaylist() || this.sheet === null) {
      return;
    }
    this.applyPlaylistTracksRemoval([track.uid], `已从歌单移除「${track.title}」`);
  }

  private applyPlaylistTracksRemoval(uids: string[], successMsg: string): void {
    if (this.sheet === null || uids.length === 0) {
      return;
    }
    const playlistId = this.sheet.raw_id;
    const removeSet = new Set<string>(uids);
    const remaining = this.sheet.tracks.filter((t: Track) => !removeSet.has(t.uid));
    const nextCover = remaining.find((t: Track) => (t.artwork_url ?? '').trim().length > 0)?.artwork_url;
    this.sheet = {
      plugin_id: this.sheet.plugin_id,
      raw_id: this.sheet.raw_id,
      title: this.sheet.title,
      artist: this.sheet.artist,
      cover_url: nextCover,
      description: this.sheet.description,
      play_count: this.sheet.play_count,
      tracks: remaining,
      extra_json: this.sheet.extra_json
    };
    this.visibleTracks = this.visibleTracks.filter((t: Track) => !removeSet.has(t.uid));
    uids.forEach((uid: string) => this.entriesByUid.delete(uid));
    this.trackDataSource.removeByUids(removeSet);
    WhaleStore.get().showSuccess(successMsg);
    WhaleCoreBridge.removeTracksFromPlaylist(playlistId, uids)
      .then(() => {
        WhaleStore.get().refreshPlaylists();
      })
      .catch((err: Object) => {
        WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
        this.loadDetail();
      });
  }

  private async batchAddToPlaylist(pl: Playlist): Promise<void> {
    const list = this.selectedTracks();
    if (list.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    try {
      await WhaleCoreBridge.addTracksToPlaylist(pl.id, list);
      await WhaleStore.get().refreshPlaylists();
      this.exitSelectionMode();
      WhaleStore.get().showSuccess(`已将 ${list.length} 首歌曲添加到「${pl.name}」`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async batchDownloadSelected(quality: AudioQuality, label: string): Promise<void> {
    const list = this.selectedTracks();
    if (list.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    try {
      await WhaleCoreBridge.enqueueDownload(list, quality);
      WhaleStore.get().refreshDownloads();
      this.exitSelectionMode();
      WhaleStore.get().showSuccess(`已将 ${list.length} 首歌曲（${label}）加入下载队列`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private async downloadAllWithQuality(quality: AudioQuality, label: string): Promise<void> {
    const list = this.tracks();
    if (list.length === 0) {
      return;
    }
    try {
      await WhaleCoreBridge.enqueueDownload(list, quality);
      WhaleStore.get().refreshDownloads();
      WhaleStore.get().showSuccess(`已将 ${list.length} 首歌曲（${label}）加入下载队列`);
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  private headerPlaceholderIcon(): Resource {
    if (this.param.detailKind === 'artist') {
      return $r('sys.symbol.person_fill');
    }
    if (this.param.detailKind === 'album') {
      return $r('sys.symbol.opticaldisc');
    }
    return $r('sys.symbol.music_note_list');
  }

  private kindLabel(): string {
    if (this.param.detailKind === 'artist') {
      return '歌手作品';
    }
    if (this.param.detailKind === 'album') {
      return '专辑';
    }
    if (this.param.detailKind === 'topList' || this.param.isTopList) {
      return '精选榜单';
    }
    if (this.param.pluginId === 'library') {
      return '自建歌单';
    }
    return '歌单';
  }

  private applySortMode(mode: PlaylistSortMode): void {
    this.sortMode = mode;
    WhaleStore.get().setPlaylistSortMode(this.sortStorageKey(), mode);
    this.rebuildVisibleTracks();
  }

  @Builder
  SortModeMenu() {
    Menu() {
      MenuItem({ content: '默认顺序' })
        .selected(this.sortMode === 'default')
        .onClick(() => {
          this.applySortMode('default');
        })
      MenuItem({ content: '按歌名排序' })
        .selected(this.sortMode === 'title')
        .onClick(() => {
          this.applySortMode('title');
        })
      MenuItem({ content: '按歌手排序' })
        .selected(this.sortMode === 'artist')
        .onClick(() => {
          this.applySortMode('artist');
        })
      MenuItem({ content: '倒序排列' })
        .selected(this.sortMode === 'reverse')
        .onClick(() => {
          this.applySortMode('reverse');
        })
    }
  }

  @Builder
  LeftHeroActionMenu() {
    Menu() {
      if (this.visibleTracks.length > 0) {
        MenuItem({ content: '全部添加到播放列表' })
          .onClick(() => {
            const added = WhaleStore.get().addTracksToQueue(this.visibleTracks);
            WhaleStore.get().showSuccess(
              added > 0 ? `已将 ${added} 首歌曲添加到播放列表` : '当前曲目均已在播放列表中'
            );
          })
      }
      if (this.param.pluginId === 'library') {
        MenuItem({ content: '前往首页搜索添加' })
          .onClick(() => {
            const cur = AppStorage.get<number>('wm_jumpHomeSearchTick') ?? 0;
            AppStorage.setOrCreate<number>('wm_jumpHomeSearchTick', cur + 1);
          })
        if (this.favorites.length > 0 && (this.sheet?.raw_id ?? '').length > 0) {
          MenuItem({ content: `从「收藏」导入（${this.favorites.length} 首）` })
            .onClick(async () => {
              try {
                await WhaleCoreBridge.addTracksToPlaylist(this.sheet!.raw_id, this.favorites);
                await WhaleStore.get().refreshPlaylists();
                await this.loadDetail();
                WhaleStore.get().showSuccess(`已从「收藏」导入 ${this.favorites.length} 首歌曲`);
              } catch (err) {
                WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
              }
            })
        }
      } else {
        MenuItem({ content: '收藏全部歌曲' })
          .onClick(() => {
            const list = this.tracks();
            const added = WhaleStore.get().addFavoritesInBackground(list);
            WhaleStore.get().showSuccess(added > 0 ? `已收藏 ${added} 首歌曲` : '全部歌曲均已在「收藏」中');
          })
        if (this.customPlaylists().length > 0) {
          // 去掉多余分组标题，直接展示可存入的自建歌单列表
          MenuItemGroup() {
            ForEach(this.customPlaylists(), (pl: Playlist) => {
              MenuItem({ content: pl.name })
                .onClick(async () => {
                  const list = this.tracks();
                  if (list.length === 0) {
                    return;
                  }
                  try {
                    await WhaleCoreBridge.addTracksToPlaylist(pl.id, list);
                    await WhaleStore.get().refreshPlaylists();
                    WhaleStore.get().showSuccess(`已将 ${list.length} 首歌曲存入「${pl.name}」`);
                  } catch (err) {
                    WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                  }
                })
            }, (pl: Playlist) => pl.id)
          }
        }
      }
    }
  }

  @Builder
  DownloadAllQualityMenu() {
    Menu() {
      MenuItem({ content: '无损' })
        .onClick(() => {
          this.downloadAllWithQuality('super', '无损');
        })
      MenuItem({ content: '极高' })
        .onClick(() => {
          this.downloadAllWithQuality('high', '极高');
        })
      MenuItem({ content: '高品质' })
        .onClick(() => {
          this.downloadAllWithQuality('standard', '高品质');
        })
      MenuItem({ content: '标准' })
        .onClick(() => {
          this.downloadAllWithQuality('low', '标准');
        })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        if (this.loading) {
          Column({ space: 12 }) {
            LoadingProgress().width(36).height(36).color(WhaleTheme.ACCENT_PRIMARY)
            Text('正在加载曲目列表…')
              .fontSize(WhaleTheme.BODY_M)
              .fontColor(WhaleTheme.TEXT_SECONDARY)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ top: WhaleTheme.contentTopInset(this.topSafeVp) })
          .justifyContent(FlexAlign.Center)
        } else if (this.loadFailed) {
          Column() {
            EmptyStateView({
              icon: $r('sys.symbol.exclamationmark_circle_fill'),
              title: '加载失败',
              subtitle: '网络或平台接口暂时不可用，请重试',
              actionTitle: '重新加载',
              onAction: () => {
                this.loadDetail();
              }
            })
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ top: WhaleTheme.contentTopInset(this.topSafeVp) })
          .justifyContent(FlexAlign.Center)
        } else {
          List({ space: WhaleTheme.GAP_CARD }) {
            ListItem() {
              Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
            }

            // 1. 头部无外框信息区（参考现代歌单排布：左 104vp 封面 + 右标题，下方双圆角胶囊操作）
            ListItem() {
              Column({ space: 18 }) {
                Row({ space: 16 }) {
                  G2Artwork({
                    imageUrl: this.sheet?.cover_url ?? this.param.coverUrl ?? '',
                    fixedSize: this.breakpoint === 'sm' ? 104 : 124,
                    radius: 14,
                    isCircle: this.param.detailKind === 'artist',
                    placeholderIcon: this.headerPlaceholderIcon(),
                    iconSize: 40,
                    withShadow: true
                  })

                  Column({ space: 6 }) {
                    Text(this.sheet?.title ?? this.param.title)
                      .fontSize(WhaleTheme.TITLE_S)
                      .fontWeight(FontWeight.Bold)
                      .lineHeight(26)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })

                    Row({ space: 6 }) {
                      if (isBuiltinPlatformId(this.param.pluginId)) {
                        PlatformLogo({ platformId: this.param.pluginId, logoSize: 15 })
                      }
                      Text(
                        (this.sheet?.artist ?? '').length > 0
                          ? `${this.sheet?.artist} · ${this.kindLabel()}`
                          : this.kindLabel()
                      )
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_SECONDARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                // 双全宽半圆胶囊主按钮（高度 44vp / r=22vp 为原生半圆，无需额外 G2ClipBox）
                Row({ space: 12 }) {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 6 }) {
                      SymbolGlyph($r('sys.symbol.plus_square'))
                        .fontSize(17)
                        .fontColor([WhaleTheme.TEXT_PRIMARY])
                      Text(this.param.pluginId === 'library' ? '添加歌曲' : '存入歌单')
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                    }
                  }
                  .layoutWeight(1)
                  .height(44)
                  .backgroundColor(this.isDarkMode ? WhaleTheme.SURFACE_ELEVATED : WhaleTheme.SURFACE_CARD)
                  .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })
                  .borderRadius(22)
                  .bindMenu(this.LeftHeroActionMenu(), {
                    systemMaterial: WhaleTheme.createThickMaterial()
                  })

                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 6 }) {
                      SymbolGlyph($r('sys.symbol.arrow_down_circle'))
                        .fontSize(17)
                        .fontColor([WhaleTheme.TEXT_PRIMARY])
                      Text('下载')
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                    }
                  }
                  .layoutWeight(1)
                  .height(44)
                  .backgroundColor(this.isDarkMode ? WhaleTheme.SURFACE_ELEVATED : WhaleTheme.SURFACE_CARD)
                  .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })
                  .borderRadius(22)
                  .bindMenu(this.DownloadAllQualityMenu(), {
                    systemMaterial: WhaleTheme.createThickMaterial()
                  })
                }
                .width('100%')
              }
              .width('100%')
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint),
                top: 6,
                bottom: 4
              })
            }

            // 2. 曲目操控栏：播放全部 N + 排序 + 多选
            if (this.tracks().length > 0) {
              ListItem() {
                Row() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 8 }) {
                      SymbolGlyph($r('sys.symbol.play_circle_fill'))
                        .fontSize(26)
                        .fontColor([WhaleTheme.ACCENT_PRIMARY])
                      Text(`播放全部 ${this.visibleTracks.length}`)
                        .fontSize(16)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                    }
                  }
                  .height(WhaleTheme.TOUCH_MIN)
                  .padding({ left: 2, right: 10 })
                  .backgroundColor(Color.Transparent)
                  .borderRadius(20)
                  .accessibilityText('播放全部')
                  .onClick(() => {
                    const list = this.visibleTracks;
                    if (list.length > 0) {
                      WhaleStore.get().playTrack(list[0], list);
                    }
                  })

                  Blank()

                  Row({ space: 2 }) {
                    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                      SymbolGlyph($r('sys.symbol.sort'))
                        .fontSize(20)
                        .fontColor([this.sortMode !== 'default' ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY])
                    }
                    .width(38)
                    .height(38)
                    .responseRegion({ x: -1, y: -1, width: 40, height: 40 })
                    .accessibilityText('曲目排序')
                    .bindMenu(this.SortModeMenu(), {
                      systemMaterial: WhaleTheme.createThickMaterial()
                    })

                    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                      SymbolGlyph($r('sys.symbol.list_checkmark'))
                        .fontSize(20)
                        .fontColor([this.selectionMode ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY])
                    }
                    .width(38)
                    .height(38)
                    .responseRegion({ x: -1, y: -1, width: 40, height: 40 })
                    .accessibilityText('批量多选')
                    .onClick(() => {
                      if (this.selectionMode) {
                        this.exitSelectionMode();
                      } else {
                        this.startSelectionMode();
                      }
                    })
                  }
                }
                .width('100%')
                .padding({
                  left: WhaleTheme.pageMargin(this.breakpoint),
                  right: WhaleTheme.pageMargin(this.breakpoint),
                  top: 2,
                  bottom: 2
                })
              }
            }

            if (this.visibleTracks.length === 0) {
              ListItem() {
                Column() {
                  G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                    EmptyStateView({
                      icon: $r('sys.symbol.music_note_list'),
                      title: this.filterQuery.trim().length > 0 ? '未找到匹配歌曲' : '暂无歌曲',
                      subtitle: this.filterQuery.trim().length > 0 ? '尝试更换关键词，或点击取消显示全部曲目' : '当前列表还没有可播放的曲目'
                    })
                  }
                }
                .width('100%')
                .padding({
                  left: WhaleTheme.pageMargin(this.breakpoint),
                  right: WhaleTheme.pageMargin(this.breakpoint)
                })
              }
            } else {
              // 全断点统一采用 ListItemGroup + LazyForEach + @Reusable 按需虚拟化，消除宽屏千首卡顿
              ListItemGroup({ space: 0 }) {
                LazyForEach(this.trackDataSource, (entry: TrackListEntry) => {
                  ListItem() {
                    ReactiveTrackRow({
                      entry: entry,
                      onToggleSelect: () => {
                        this.toggleTrackSelected(entry.track.uid);
                      },
                      onLongPress: () => {
                        this.enterSelectionMode(entry.track);
                      },
                      onRemoveFromPlaylist: this.isCustomPlaylist()
                        ? () => {
                            this.removeSingleTrackFromPlaylist(entry.track);
                          }
                        : undefined,
                      onPlay: () => {
                        WhaleStore.get().playTrack(entry.track, this.visibleTracks);
                      }
                    })
                  }
                  .padding({
                    left: this.trackListSidePadding(),
                    right: this.trackListSidePadding()
                  })
                }, (entry: TrackListEntry, idx: number) => `${entry.track.uid}#${idx}`)
              }
            }

            ListItem() {
              Column().height(
                this.selectionMode
                  ? Math.max(WhaleTheme.GAP_MD, this.bottomSafeVp) + 96
                  : WhaleTheme.contentBottomInset(this.bottomSafeVp)
              )
            }
          }
          .width('100%')
          .layoutWeight(1)
          .cachedCount(6)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%')
      .height('100%')

      // 多选模式：顶部悬浮状态胶囊 + 底部居中玻璃操作栏（与 Dock 衔接，自下方缓慢放大浮起）
      if (this.multiSelectOverlayMounted) {
        Column() {
          MultiSelectTopPill({
            selectedCount: this.selectedUids.length,
            totalCount: this.visibleTracks.length,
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
            selectedCount: this.selectedUids.length,
            isFavoritesPage: false,
            isCustomPlaylist: this.isCustomPlaylist(),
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
              this.batchAddToPlaylist(pl);
            },
            onBatchDownload: (quality: AudioQuality, label: string) => {
              this.batchDownloadSelected(quality, label);
            },
            onBatchRemoveFromPlaylist: () => {
              this.batchRemoveSelectedFromPlaylist();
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
