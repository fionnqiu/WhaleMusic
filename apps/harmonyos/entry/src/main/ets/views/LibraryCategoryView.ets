import { curves } from '@kit.ArkUI';
import {
  AudioQuality,
  Playlist,
  PluginMeta,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { PlaylistSortMode, WhaleStore } from '../state/WhaleStore';
import { TrackRow } from '../components/TrackRow';
import { ReactiveTrackRow, TrackListDataSource, TrackListEntry } from '../components/TrackListDataSource';
import { SheetNavParam } from '../components/SheetDetailView';
import { G2Artwork, G2Card, G2ClipBox } from '../components/G2Container';
import { EmptyStateView } from '../components/EmptyStateView';
import { MultiSelectBottomDock, MultiSelectTopPill } from '../components/MultiSelectBars';

export type LibraryCategoryType = 'favorites' | 'playlists' | 'history';

export interface LibraryCategoryParam {
  category: LibraryCategoryType;
  title: string;
}

/**
 * 「我的」二级详情容器页（HarmonyOS 7 沉浸光感 + G2 连续圆角精修）：
 * - 承载应用内「收藏」「自定义歌单」「最近播放」完整操作；
 * - 顶部/底部留出 `HdsNavDestination` 安全内边距，曲目与歌单均收纳于雪域灰层级 `G2Card`。
 */
@Component
export struct LibraryCategoryView {
  @Prop param: LibraryCategoryParam = { category: 'favorites', title: '收藏' };

  @StorageProp('wm_favorites') @Watch('onFavoritesChanged') favorites: Track[] = [];
  @StorageProp('wm_favoriteUids') @Watch('onFavoriteUidsChanged') favoriteUids: string[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_history') @Watch('onHistoryChanged') history: Track[] = [];
  @StorageProp('wm_currentTrack') @Watch('onCurrentTrackChanged') currentTrack: Track | null = null;
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_activePluginId') activePluginId: string = '';
  @StorageProp('wm_exitSelectionTick') @Watch('onExitSelectionTick') exitSelectionTick: number = 0;
  @StorageProp('wm_sheetFilterQuery') @Watch('onExternalFilterChanged') externalFilterQuery: string = '';
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private newPlaylistName: string = '';
  @State private importSheetUrl: string = '';
  @State private selectionMode: boolean = false;
  @State private selectedUids: string[] = [];
  // 多选操作栏延迟浮起进度（0 = 收起在底部缩略态；1 = 放大上浮就位）
  @State private multiSelectOverlayMounted: boolean = false;
  @State private multiSelectBarP: number = 0;
  @State private sortMode: PlaylistSortMode = 'default';
  @State private filterQuery: string = '';
  @State private visibleFavorites: Track[] = [];
  private favDataSource: TrackListDataSource = new TrackListDataSource();
  private favEntryByUid: Map<string, TrackListEntry> = new Map();
  private histDataSource: TrackListDataSource = new TrackListDataSource();
  private histEntryByUid: Map<string, TrackListEntry> = new Map();
  private lastHistFavSet: Set<string> = new Set();
  private selectionRevealTimerId: number = -1;
  private selectionUnmountTimerId: number = -1;

  aboutToAppear(): void {
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', false);
    if (this.param.category === 'favorites') {
      this.sortMode = WhaleStore.get().getPlaylistSortMode('favorites');
      this.filterQuery = this.externalFilterQuery;
      this.rebuildVisibleFavorites();
    } else if (this.param.category === 'history') {
      this.rebuildHistoryEntries();
    }
  }

  onExternalFilterChanged(): void {
    if (this.param.category !== 'favorites') {
      return;
    }
    if (this.filterQuery !== this.externalFilterQuery) {
      this.filterQuery = this.externalFilterQuery;
      this.rebuildVisibleFavorites();
    }
  }

  private computeVisibleFavorites(): Track[] {
    const q = this.filterQuery.trim().toLowerCase();
    const list = q.length > 0
      ? this.favorites.filter((t: Track) =>
          t.title.toLowerCase().includes(q)
          || t.artist.toLowerCase().includes(q)
          || (t.album ?? '').toLowerCase().includes(q)
        )
      : this.favorites.slice();
    if (this.sortMode === 'title') {
      list.sort((a: Track, b: Track) => a.title.localeCompare(b.title, 'zh-CN'));
    } else if (this.sortMode === 'artist') {
      list.sort((a: Track, b: Track) => a.artist.localeCompare(b.artist, 'zh-CN'));
    } else if (this.sortMode === 'reverse') {
      list.reverse();
    }
    return list;
  }

  private rebuildVisibleFavorites(): void {
    const list = this.computeVisibleFavorites();
    this.visibleFavorites = list;
    const nextMap = new Map<string, TrackListEntry>();
    const activeUid = this.currentTrack?.uid ?? '';
    const picked = new Set<string>(this.selectedUids);
    const entries: TrackListEntry[] = [];
    for (let i = 0; i < list.length; i++) {
      const t = list[i];
      const entry = new TrackListEntry(
        t,
        activeUid === t.uid,
        this.selectionMode,
        picked.has(t.uid),
        i < list.length - 1,
        true
      );
      entries.push(entry);
      nextMap.set(t.uid, entry);
    }
    this.favEntryByUid = nextMap;
    this.favDataSource.replaceAll(entries);
  }

  private syncFavEntryStates(): void {
    const activeUid = this.currentTrack?.uid ?? '';
    const picked = new Set<string>(this.selectedUids);
    this.favEntryByUid.forEach((entry: TrackListEntry, uid: string) => {
      entry.isActive = activeUid === uid;
      entry.selectionMode = this.selectionMode;
      entry.isSelected = picked.has(uid);
    });
  }

  onFavoritesChanged(): void {
    if (this.param.category === 'favorites') {
      this.rebuildVisibleFavorites();
    }
  }

  onCurrentTrackChanged(): void {
    if (this.param.category === 'favorites') {
      this.syncFavEntryStates();
    } else if (this.param.category === 'history') {
      this.syncHistEntryStates();
    }
  }

  onHistoryChanged(): void {
    if (this.param.category === 'history') {
      this.rebuildHistoryEntries();
    }
  }

  onFavoriteUidsChanged(): void {
    if (this.param.category !== 'history') {
      return;
    }
    const nextSet = new Set(this.favoriteUids);
    this.histEntryByUid.forEach((entry: TrackListEntry, uid: string) => {
      const wasFav = this.lastHistFavSet.has(uid);
      const isFav = nextSet.has(uid);
      if (wasFav !== isFav) {
        entry.isFavorite = isFav;
      }
    });
    this.lastHistFavSet = nextSet;
  }

  private rebuildHistoryEntries(): void {
    const list = this.history;
    const nextMap = new Map<string, TrackListEntry>();
    const activeUid = this.currentTrack?.uid ?? '';
    const favSet = new Set(this.favoriteUids);
    this.lastHistFavSet = favSet;
    const entries: TrackListEntry[] = [];
    for (let i = 0; i < list.length; i++) {
      const t = list[i];
      const entry = new TrackListEntry(t, activeUid === t.uid, false, false, i < list.length - 1, favSet.has(t.uid));
      entries.push(entry);
      nextMap.set(t.uid, entry);
    }
    this.histEntryByUid = nextMap;
    this.histDataSource.replaceAll(entries);
  }

  private syncHistEntryStates(): void {
    const activeUid = this.currentTrack?.uid ?? '';
    this.histEntryByUid.forEach((entry: TrackListEntry, uid: string) => {
      entry.isActive = activeUid === uid;
    });
  }

  private favoritesCoverUrl(): string {
    for (let i = 0; i < this.favorites.length; i++) {
      const art = (this.favorites[i].artwork_url ?? '').trim();
      if (art.length > 0) {
        return art;
      }
    }
    return '';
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
      this.syncFavEntryStates();
      AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', true);
      this.scheduleMultiSelectBarReveal();
    } else {
      this.toggleTrackSelected(track.uid);
    }
  }

  private startSelectionMode(): void {
    if (this.favorites.length === 0) {
      return;
    }
    this.selectionMode = true;
    this.selectedUids = [];
    this.syncFavEntryStates();
    AppStorage.setOrCreate<boolean>('wm_sheetSelectionMode', true);
    this.scheduleMultiSelectBarReveal();
  }

  private toggleTrackSelected(uid: string): void {
    const idx = this.selectedUids.indexOf(uid);
    if (idx === -1) {
      this.selectedUids = this.selectedUids.concat([uid]);
    } else {
      this.selectedUids = this.selectedUids.filter((u: string) => u !== uid);
    }
    this.syncFavEntryStates();
  }

  private toggleSelectAll(): void {
    const list = this.visibleFavorites;
    if (list.length === 0) {
      return;
    }
    if (this.selectedUids.length >= list.length) {
      this.selectedUids = [];
    } else {
      this.selectedUids = list.map((t: Track) => t.uid);
    }
    this.syncFavEntryStates();
  }

  private exitSelectionMode(): void {
    if (this.selectionRevealTimerId >= 0) {
      clearTimeout(this.selectionRevealTimerId);
      this.selectionRevealTimerId = -1;
    }
    this.selectionMode = false;
    this.selectedUids = [];
    this.syncFavEntryStates();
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

  private selectedFavoriteTracks(): Track[] {
    const picked = new Set<string>(this.selectedUids);
    return this.favorites.filter((t: Track) => picked.has(t.uid));
  }

  private async batchAddFavoritesToPlaylist(pl: Playlist): Promise<void> {
    const list = this.selectedFavoriteTracks();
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

  private async batchDownloadFavorites(quality: AudioQuality, label: string): Promise<void> {
    const list = this.selectedFavoriteTracks();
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

  private trackListSidePadding(): number {
    return Math.max(6, WhaleTheme.pageMargin(this.breakpoint) - 10);
  }

  private batchAddFavoritesToQueue(): void {
    const list = this.selectedFavoriteTracks();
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

  private batchUnfavoriteSelected(): void {
    const list = this.selectedFavoriteTracks();
    if (list.length === 0) {
      WhaleStore.get().showToast('请先选择歌曲');
      return;
    }
    const uids = list.map((t: Track) => t.uid);
    this.exitSelectionMode();
    const removed = WhaleStore.get().removeFavoritesInBackground(uids);
    WhaleStore.get().showSuccess(`已从「收藏」移除 ${removed} 首歌曲`);
  }

  /** 仅展示用户自定义歌单（排除历史遗留的云端同步副本）。 */
  private customPlaylists(): Playlist[] {
    return this.playlists.filter((p: Playlist) => !(p.source_url ?? '').startsWith('cloud:'));
  }

  private applyFavoritesSortMode(mode: PlaylistSortMode): void {
    this.sortMode = mode;
    WhaleStore.get().setPlaylistSortMode('favorites', mode);
    this.rebuildVisibleFavorites();
  }

  @Builder
  FavoritesSortMenu() {
    Menu() {
      MenuItem({ content: '默认顺序' })
        .selected(this.sortMode === 'default')
        .onClick(() => {
          this.applyFavoritesSortMode('default');
        })
      MenuItem({ content: '按歌名排序' })
        .selected(this.sortMode === 'title')
        .onClick(() => {
          this.applyFavoritesSortMode('title');
        })
      MenuItem({ content: '按歌手排序' })
        .selected(this.sortMode === 'artist')
        .onClick(() => {
          this.applyFavoritesSortMode('artist');
        })
      MenuItem({ content: '倒序排列' })
        .selected(this.sortMode === 'reverse')
        .onClick(() => {
          this.applyFavoritesSortMode('reverse');
        })
    }
  }

  @Builder
  FavoritesSavePlaylistMenu() {
    Menu() {
      if (this.customPlaylists().length === 0) {
        MenuItem({ content: '暂无自建歌单，请先在「我的」中新建' })
          .enabled(false)
      } else {
        ForEach(this.customPlaylists(), (pl: Playlist) => {
          MenuItem({ content: pl.name })
            .onClick(async () => {
              if (this.favorites.length === 0) {
                return;
              }
              try {
                await WhaleCoreBridge.addTracksToPlaylist(pl.id, this.favorites);
                await WhaleStore.get().refreshPlaylists();
                WhaleStore.get().showSuccess(`已将 ${this.favorites.length} 首歌曲存入「${pl.name}」`);
              } catch (err) {
                WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
              }
            })
        }, (pl: Playlist) => pl.id)
      }
    }
  }

  @Builder
  FavoritesDownloadAllMenu() {
    Menu() {
      MenuItem({ content: '无损' })
        .onClick(async () => {
          await WhaleCoreBridge.enqueueDownload(this.favorites, 'super');
          WhaleStore.get().refreshDownloads();
          WhaleStore.get().showSuccess(`已将 ${this.favorites.length} 首歌曲（无损）加入下载队列`);
        })
      MenuItem({ content: '极高' })
        .onClick(async () => {
          await WhaleCoreBridge.enqueueDownload(this.favorites, 'high');
          WhaleStore.get().refreshDownloads();
          WhaleStore.get().showSuccess(`已将 ${this.favorites.length} 首歌曲（极高）加入下载队列`);
        })
      MenuItem({ content: '高品质' })
        .onClick(async () => {
          await WhaleCoreBridge.enqueueDownload(this.favorites, 'standard');
          WhaleStore.get().refreshDownloads();
          WhaleStore.get().showSuccess(`已将 ${this.favorites.length} 首歌曲（高品质）加入下载队列`);
        })
      MenuItem({ content: '标准' })
        .onClick(async () => {
          await WhaleCoreBridge.enqueueDownload(this.favorites, 'low');
          WhaleStore.get().refreshDownloads();
          WhaleStore.get().showSuccess(`已将 ${this.favorites.length} 首歌曲（标准）加入下载队列`);
        })
    }
  }

  private async openPlaylist(pl: Playlist): Promise<void> {
    try {
      const tracks = await WhaleCoreBridge.getPlaylistTracks(pl.id);
      const navParam: SheetNavParam = {
        pluginId: 'library',
        title: pl.name,
        coverUrl: pl.cover_url,
        extraJson: '{}',
        isTopList: false,
        preloadedSheet: {
          plugin_id: 'library',
          raw_id: pl.id,
          title: pl.name,
          cover_url: pl.cover_url,
          tracks: tracks,
          extra_json: '{}'
        }
      };
      this.navPathStack.pushPath({ name: 'SheetDetail', param: navParam });
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        if (this.param.category === 'favorites') {
          List({ space: WhaleTheme.GAP_CARD }) {
            ListItem() {
              Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
            }

            // 1. 无外框歌单风格头部：左 104vp 封面 + 右标题，下方双全宽胶囊按钮
            ListItem() {
              Column({ space: 18 }) {
                Row({ space: 16 }) {
                  G2Artwork({
                    imageUrl: this.favoritesCoverUrl(),
                    fixedSize: this.breakpoint === 'sm' ? 104 : 124,
                    radius: 14,
                    placeholderIcon: $r('sys.symbol.heart_fill'),
                    iconSize: 40,
                    withShadow: true,
                    placeholderBg: WhaleTheme.CARD_ROSE_SOFT,
                    placeholderTint: WhaleTheme.ACCENT_ROSE
                  })

                  Column({ space: 6 }) {
                    Text('收藏')
                      .fontSize(WhaleTheme.TITLE_S)
                      .fontWeight(FontWeight.Bold)
                      .lineHeight(26)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                      .maxLines(2)

                    Text('本地收藏歌单')
                      .fontSize(WhaleTheme.BODY_S)
                      .fontColor(WhaleTheme.TEXT_SECONDARY)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                if (this.favorites.length > 0) {
                  Row({ space: 12 }) {
                    Column() {
                      G2ClipBox({ radius: 22, boxWidth: '100%' }) {
                        Button({ type: ButtonType.Normal, stateEffect: true }) {
                          Row({ space: 6 }) {
                            SymbolGlyph($r('sys.symbol.plus_square'))
                              .fontSize(17)
                              .fontColor([WhaleTheme.TEXT_PRIMARY])
                            Text('存入歌单')
                              .fontSize(WhaleTheme.BODY_M)
                              .fontWeight(FontWeight.Medium)
                              .fontColor(WhaleTheme.TEXT_PRIMARY)
                          }
                        }
                        .width('100%')
                        .height(44)
                        .backgroundColor(this.isDarkMode ? WhaleTheme.SURFACE_ELEVATED : WhaleTheme.SURFACE_CARD)
                        .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })
                        .borderRadius(22)
                        .bindMenu(this.FavoritesSavePlaylistMenu(), {
                          systemMaterial: WhaleTheme.createThickMaterial()
                        })
                      }
                    }
                    .layoutWeight(1)

                    Column() {
                      G2ClipBox({ radius: 22, boxWidth: '100%' }) {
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
                        .width('100%')
                        .height(44)
                        .backgroundColor(this.isDarkMode ? WhaleTheme.SURFACE_ELEVATED : WhaleTheme.SURFACE_CARD)
                        .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })
                        .borderRadius(22)
                        .bindMenu(this.FavoritesDownloadAllMenu(), {
                          systemMaterial: WhaleTheme.createThickMaterial()
                        })
                      }
                    }
                    .layoutWeight(1)
                  }
                  .width('100%')
                }
              }
              .width('100%')
              .padding({
                left: WhaleTheme.pageMargin(this.breakpoint),
                right: WhaleTheme.pageMargin(this.breakpoint),
                top: 6,
                bottom: 4
              })
            }

            if (this.favorites.length > 0) {
              // 2. 曲目操控栏：播放全部 N + 排序 + 多选
              ListItem() {
                Row() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Row({ space: 8 }) {
                      SymbolGlyph($r('sys.symbol.play_circle_fill'))
                        .fontSize(26)
                        .fontColor([WhaleTheme.ACCENT_PRIMARY])
                      Text(`播放全部 ${this.visibleFavorites.length}`)
                        .fontSize(16)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                    }
                  }
                  .height(40)
                  .padding({ left: 0, right: 10 })
                  .backgroundColor(Color.Transparent)
                  .borderRadius(20)
                  .accessibilityText('播放全部')
                  .onClick(() => {
                    const list = this.visibleFavorites;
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
                    .responseRegion({ x: -3, y: -3, width: 44, height: 44 })
                    .accessibilityText('曲目排序')
                    .bindMenu(this.FavoritesSortMenu(), {
                      systemMaterial: WhaleTheme.createThickMaterial()
                    })

                    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                      SymbolGlyph($r('sys.symbol.list_checkmark'))
                        .fontSize(20)
                        .fontColor([this.selectionMode ? WhaleTheme.ACCENT_PRIMARY : WhaleTheme.TEXT_SECONDARY])
                    }
                    .width(38)
                    .height(38)
                    .responseRegion({ x: -3, y: -3, width: 44, height: 44 })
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

              if (this.visibleFavorites.length === 0) {
                ListItem() {
                  Column() {
                    G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                      EmptyStateView({
                        icon: $r('sys.symbol.heart_fill'),
                        title: '未找到匹配歌曲',
                        subtitle: '尝试更换关键词，或点击取消显示全部收藏'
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
                ListItemGroup({ space: 0 }) {
                  LazyForEach(this.favDataSource, (entry: TrackListEntry) => {
                    ListItem() {
                      ReactiveTrackRow({
                        entry: entry,
                        onToggleSelect: () => {
                          this.toggleTrackSelected(entry.track.uid);
                        },
                        onLongPress: () => {
                          this.enterSelectionMode(entry.track);
                        },
                        onPlay: () => {
                          WhaleStore.get().playTrack(entry.track, this.visibleFavorites);
                        }
                      })
                    }
                    .padding({
                      left: this.trackListSidePadding(),
                      right: this.trackListSidePadding()
                    })
                  }, (entry: TrackListEntry) => entry.track.uid)
                }
              }
            } else {
              ListItem() {
                Column() {
                  G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                    EmptyStateView({
                      icon: $r('sys.symbol.heart_fill'),
                      title: '暂无收藏歌曲',
                      subtitle: '在歌曲列表或播放页点击红心即可收藏'
                    })
                  }
                }
                .width('100%')
                .padding({
                  left: WhaleTheme.pageMargin(this.breakpoint),
                  right: WhaleTheme.pageMargin(this.breakpoint)
                })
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
      } else if (this.param.category === 'playlists') {
        List({ space: WhaleTheme.GAP_CARD }) {
          ListItem() {
            Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
          }

          ListItem() {
            G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 14 }) {
              Column({ space: WhaleTheme.GAP_CARD }) {
                Row({ space: 8 }) {
                  Column() {
                    G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                      TextInput({ text: this.newPlaylistName, placeholder: '输入新歌单名称' })
                        .width('100%')
                        .height(42)
                        .borderRadius(WhaleTheme.RADIUS_MD)
                        .backgroundColor(WhaleTheme.SURFACE_INPUT)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .placeholderColor(WhaleTheme.TEXT_MUTED)
                        .onChange((val: string) => {
                          this.newPlaylistName = val;
                        })
                    }
                  }
                  .layoutWeight(1)
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
                    Button('新建')
                      .height(42)
                      .padding({ left: 18, right: 18 })
                      .fontSize(WhaleTheme.BODY_M)
                      .fontColor('#FFFFFF')
                      .backgroundColor(WhaleTheme.ACCENT_PRIMARY)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(async () => {
                        const name = this.newPlaylistName.trim();
                        if (name.length === 0) {
                          return;
                        }
                        try {
                          await WhaleCoreBridge.createPlaylist(name);
                          this.newPlaylistName = '';
                          await WhaleStore.get().refreshPlaylists();
                          WhaleStore.get().showSuccess(`已创建歌单「${name}」`);
                        } catch (err) {
                          WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                        }
                      })
                  }
                }
                .width('100%')

                Row({ space: 8 }) {
                  Column() {
                    G2ClipBox({ radius: WhaleTheme.RADIUS_MD, boxWidth: '100%' }) {
                      TextInput({ text: this.importSheetUrl, placeholder: '粘贴外部歌单链接或歌单 ID' })
                        .width('100%')
                        .height(42)
                        .borderRadius(WhaleTheme.RADIUS_MD)
                        .backgroundColor(WhaleTheme.SURFACE_INPUT)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .placeholderColor(WhaleTheme.TEXT_MUTED)
                        .onChange((val: string) => {
                          this.importSheetUrl = val;
                        })
                    }
                  }
                  .layoutWeight(1)
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
                    Button('导入')
                      .height(42)
                      .padding({ left: 18, right: 18 })
                      .fontSize(WhaleTheme.BODY_M)
                      .fontColor(WhaleTheme.ACCENT_PRIMARY)
                      .backgroundColor(WhaleTheme.ACCENT_SOFT)
                      .borderRadius(WhaleTheme.RADIUS_LG)
                      .onClick(async () => {
                        const targetPlugin = this.activePluginId.length > 0
                          ? this.activePluginId
                          : (this.plugins.find((p) => p.enabled)?.id ?? '');
                        if (targetPlugin.length === 0 || this.importSheetUrl.trim().length === 0) {
                          WhaleStore.get().showError('请先启用平台并填写歌单链接');
                          return;
                        }
                        try {
                          const pl = await WhaleCoreBridge.importMusicSheet(
                            targetPlugin,
                            this.importSheetUrl.trim()
                          );
                          this.importSheetUrl = '';
                          await WhaleStore.get().refreshPlaylists();
                          WhaleStore.get().showSuccess(`已导入歌单「${pl.title}」`);
                        } catch (err) {
                          WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                        }
                      })
                  }
                }
                .width('100%')
              }
              .width('100%')
            }
          }

          if (this.customPlaylists().length === 0) {
            ListItem() {
              G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                EmptyStateView({
                  icon: $r('sys.symbol.music_note_list'),
                  title: '暂无自定义歌单',
                  subtitle: '可在上方新建歌单，或粘贴外部歌单链接一键导入'
                })
              }
            }
          } else {
            ForEach(this.customPlaylists(), (pl: Playlist) => {
              ListItem() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: 12,
                  clickable: true,
                  onCardClick: () => {
                    this.openPlaylist(pl);
                  }
                }) {
                  Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
                    G2Artwork({
                      imageUrl: pl.cover_url ?? '',
                      fixedSize: 52,
                      radius: WhaleTheme.RADIUS_SM,
                      placeholderIcon: $r('sys.symbol.music_note_list'),
                      iconSize: 22
                    })

                    Column({ space: WhaleTheme.GAP_TEXT_V }) {
                      Text(pl.name)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(`共 ${pl.track_count} 首歌曲`)
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_SECONDARY)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                      SymbolGlyph($r('sys.symbol.trash'))
                        .fontSize(17)
                        .fontColor([WhaleTheme.TEXT_SECONDARY])
                    }
                    .width(WhaleTheme.TOUCH_MIN)
                    .height(WhaleTheme.TOUCH_MIN)
                    .accessibilityText('删除歌单')
                    .onClick(async () => {
                      try {
                        const res = await this.getUIContext().getPromptAction().showDialog({
                          title: '删除歌单',
                          message: `确定删除歌单「${pl.name}」吗？该操作不可恢复。`,
                          buttons: [
                            { text: '取消', color: '#64748B' },
                            { text: '删除', color: '#EF4444' }
                          ]
                        });
                        if (res.index !== 1) {
                          return;
                        }
                        await WhaleCoreBridge.deletePlaylist(pl.id);
                        await WhaleStore.get().refreshPlaylists();
                        WhaleStore.get().showToast(`已删除歌单「${pl.name}」`);
                      } catch (err) {
                        WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
                      }
                    })
                  }
                  .width('100%')
                }
              }
            }, (pl: Playlist) => `${pl.id}_${pl.track_count}_${pl.cover_url ?? ''}`)
          }

          ListItem() {
            Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      } else {
        List({ space: WhaleTheme.GAP_CARD }) {
          ListItem() {
            Column().height(WhaleTheme.contentTopInset(this.topSafeVp))
          }

          if (this.history.length === 0) {
            ListItem() {
              Column() {
                G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                  EmptyStateView({
                    icon: $r('sys.symbol.clock'),
                    title: '暂无播放记录',
                    subtitle: '播放任意歌曲后将自动出现在这里'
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
            // 最近播放支持最多 500 条去重记录，采用 ListItemGroup + LazyForEach 虚拟化流畅渲染
            ListItemGroup({ space: 0 }) {
              LazyForEach(this.histDataSource, (entry: TrackListEntry) => {
                ListItem() {
                  ReactiveTrackRow({
                    entry: entry,
                    onPlay: () => {
                      WhaleStore.get().playTrack(entry.track, this.history);
                    }
                  })
                }
                .padding({
                  left: this.trackListSidePadding(),
                  right: this.trackListSidePadding()
                })
              }, (entry: TrackListEntry) => entry.track.uid)
            }
          }

          ListItem() {
            Column().height(WhaleTheme.contentBottomInset(this.bottomSafeVp))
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

      if (this.param.category === 'favorites' && this.multiSelectOverlayMounted) {
        Column() {
          MultiSelectTopPill({
            selectedCount: this.selectedUids.length,
            totalCount: this.visibleFavorites.length,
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
            isFavoritesPage: true,
            isCustomPlaylist: false,
            bottomSafeVp: this.bottomSafeVp,
            breakpoint: this.breakpoint,
            customPlaylists: this.customPlaylists(),
            onBatchAddToQueue: () => {
              this.batchAddFavoritesToQueue();
            },
            onBatchUnfavorite: () => {
              this.batchUnfavoriteSelected();
            },
            onBatchAddToPlaylist: (pl: Playlist) => {
              this.batchAddFavoritesToPlaylist(pl);
            },
            onBatchDownload: (quality: AudioQuality, label: string) => {
              this.batchDownloadFavorites(quality, label);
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
