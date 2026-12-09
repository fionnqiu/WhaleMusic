import { OperationType, SubHeader } from '@kit.ArkUI';
import { HomeFeed, MusicSheet, PluginMeta, Track, WhaleCoreBridge } from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { SheetNavParam } from '../components/SheetDetailView';
import { SettingsNavParam } from './SettingsView';
import { ReactiveTrackRow, TrackListDataSource, TrackListEntry } from '../components/TrackListDataSource';
import { MusicSheetDataSource } from '../components/SheetDataSource';
import { G2Artwork, G2Card } from '../components/G2Container';
import { EmptyStateView } from '../components/EmptyStateView';
import { WhaleStore } from '../state/WhaleStore';

/**
 * 首页（HarmonyOS 7 沉浸光感 + G2 连续圆角重设计）：
 * - 顶部支持原生 `Refresh` 下拉刷新（仅刷新推荐歌单与热门歌曲），移除推荐歌单右侧手动刷新按钮；
 * - 热门歌曲采用固定分页增量推荐（默认 30 首，滑到底部继续上滑每次追加 30 首并跨批次去重）；
 * - 主体采用单一 `List` + `ListItemGroup` + `LazyForEach` 虚拟化承载，推荐歌单区同步使用 `LazyForEach`。
 */
@Component
export struct DiscoverView {
  /** 首页热门歌曲默认加载与每次上滑续载的固定条数 */
  private readonly HOT_TRACK_PAGE_SIZE: number = 30;
  /** 单次向 Rust 内核预抽样的候选曲池规模，兼顾首次 30 首即时展示与多次上滑续载低延迟 */
  private readonly HOT_TRACK_FETCH_BATCH: number = 120;

  scroller: ListScroller = new ListScroller();

  @StorageProp('wm_plugins') @Watch('onPluginsUpdated') plugins: PluginMeta[] = [];
  @StorageProp('wm_currentTrack') @Watch('onCurrentTrackChanged') currentTrack: Track | null = null;
  @StorageProp('wm_favoriteUids') @Watch('onFavoriteUidsChanged') favoriteUids: string[] = [];
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private feedTracks: Track[] = [];
  @State private feedSheets: MusicSheet[] = [];
  @State private loading: boolean = false;
  @State private isRefreshing: boolean = false;
  @State private refreshStatus: RefreshStatus = RefreshStatus.Inactive;
  @State private pullOffset: number = 0;
  @State private loadingMore: boolean = false;
  @State private hasMoreTracks: boolean = true;
  @State private loadedPluginSignature: string = '';
  @State private skeletonDim: boolean = false;

  private sheetDataSource: MusicSheetDataSource = new MusicSheetDataSource();
  private trackDataSource: TrackListDataSource = new TrackListDataSource();
  private lastCurrentUid: string = '';
  private lastFavoriteSet: Set<string> = new Set();
  private pendingTrackPool: Track[] = [];
  private shownTrackKeys: Set<string> = new Set<string>();
  private lastLoadMoreMs: number = 0;

  @Builder
  EmptyRefreshBuilder() {
    // 占位空构建器：关闭 Refresh 默认顶部旋转圈（防止被状态栏与 HdsTitleBar 遮挡），
    // 改由外层 Stack 在 HdsTitleBar 正下方渲染跟随 pullOffset 的原生风格刷新胶囊。
    Row()
      .width(1)
      .height(0)
  }

  @Builder
  HomeSkeletonView() {
    // 避让状态栏 + 56vp HdsTitleBar + 与「我的」完全一致的 8vp 顶部间距 A
    Column({ space: WhaleTheme.GAP_CARD }) {
      // 推荐歌单骨架区
      Column({ space: WhaleTheme.GAP_MD }) {
        Row()
          .width(88)
          .height(20)
          .borderRadius(6)
          .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
          .margin({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint),
            top: 3,
            bottom: 3
          })

        Row({ space: WhaleTheme.GAP_CARD }) {
          ForEach([0, 1, 2], (idx: number) => {
            G2Card({
              radius: WhaleTheme.RADIUS_MD,
              cardWidth: this.sheetCardSize() + 16,
              cardPadding: 8
            }) {
              Column({ space: WhaleTheme.GAP_MD }) {
                Row()
                  .width(this.sheetCardSize())
                  .height(this.sheetCardSize())
                  .borderRadius(WhaleTheme.RADIUS_SM)
                  .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                Row()
                  .width(this.sheetCardSize() * 0.85)
                  .height(14)
                  .borderRadius(5)
                  .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                Row()
                  .width(this.sheetCardSize() * 0.58)
                  .height(14)
                  .borderRadius(5)
                  .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
              }
              .alignItems(HorizontalAlign.Start)
            }
          }, (idx: number) => `sk_sheet_${idx}`)
        }
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
        .clip(true)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      // 热门歌曲骨架区
      Column({ space: WhaleTheme.GAP_MD }) {
        Row() {
          Row()
            .width(88)
            .height(20)
            .borderRadius(6)
            .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
          Blank()
          Row()
            .width(64)
            .height(16)
            .borderRadius(6)
            .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
        }
        .width('100%')
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint),
          top: 8,
          bottom: 4
        })

        Column() {
          G2Card({
            radius: WhaleTheme.RADIUS_MD,
            cardPadding: { left: 12, right: 12, top: 8, bottom: 8 }
          }) {
            Column({ space: 14 }) {
              ForEach([0, 1, 2, 3, 4, 5, 6], (idx: number) => {
                Row({ space: 12 }) {
                  Row()
                    .width(48)
                    .height(48)
                    .borderRadius(WhaleTheme.RADIUS_ARTWORK)
                    .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                  Column({ space: 8 }) {
                    Row()
                      .width(idx % 2 === 0 ? '62%' : '48%')
                      .height(15)
                      .borderRadius(5)
                      .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                    Row()
                      .width(idx % 2 === 0 ? '42%' : '56%')
                      .height(12)
                      .borderRadius(4)
                      .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Row()
                    .width(34)
                    .height(12)
                    .borderRadius(4)
                    .backgroundColor(WhaleTheme.SURFACE_ELEVATED)
                }
                .width('100%')
              }, (idx: number) => `sk_track_${idx}`)
            }
            .width('100%')
            .padding({ top: 4, bottom: 4 })
          }
        }
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
      }
      .width('100%')

      Blank().height(WhaleTheme.tabContentBottomInset(this.bottomSafeVp))
    }
    .width('100%')
    .padding({ top: Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 8 })
    .opacity(this.skeletonDim ? 0.52 : 0.92)
    .onAppear(() => {
      this.getUIContext().animateTo({
        duration: 900,
        curve: Curve.EaseInOut,
        iterations: -1,
        playMode: PlayMode.Alternate
      }, () => {
        this.skeletonDim = true;
      });
    })
  }

  aboutToAppear(): void {
    this.loadHomeFeed();
  }

  onPluginsUpdated(): void {
    if (this.pluginSignature() !== this.loadedPluginSignature) {
      this.loadHomeFeed();
    }
  }

  private enabledPlugins(): PluginMeta[] {
    return this.plugins.filter((p) => p.enabled);
  }

  private pluginSignature(): string {
    return this.enabledPlugins().map((p: PluginMeta) => p.id).join(',');
  }

  private sheetCardSize(): number {
    return this.breakpoint === 'sm' ? 140 : 160;
  }

  onCurrentTrackChanged(): void {
    const nextUid = this.currentTrack?.uid ?? '';
    if (nextUid === this.lastCurrentUid) {
      return;
    }
    const entries = this.trackDataSource.getAll();
    for (let i = 0; i < entries.length; i++) {
      const uid = entries[i].track.uid;
      if (uid === this.lastCurrentUid) {
        entries[i].isActive = false;
      } else if (uid === nextUid) {
        entries[i].isActive = true;
      }
    }
    this.lastCurrentUid = nextUid;
  }

  onFavoriteUidsChanged(): void {
    const nextSet = new Set(this.favoriteUids);
    const entries = this.trackDataSource.getAll();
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

  private rebuildTrackDataSource(): void {
    const curUid = this.currentTrack?.uid ?? '';
    this.lastCurrentUid = curUid;
    const favSet = new Set(this.favoriteUids);
    this.lastFavoriteSet = favSet;
    const entries = this.feedTracks.map((t: Track, idx: number) =>
      new TrackListEntry(t, t.uid === curUid, false, false, idx < this.feedTracks.length - 1, favSet.has(t.uid))
    );
    this.trackDataSource.replaceAll(entries);
  }

  private isCurrent(track: Track): boolean {
    return this.currentTrack !== null && this.currentTrack.uid === track.uid;
  }

  private normalizeKey(raw: string): string {
    return raw.trim().toLowerCase().replace(/\s+/g, '');
  }

  private trackDedupKey(track: Track): string {
    const artist = (track.artist ?? '').split(/[/,&、，]/)[0] ?? '';
    return `${this.normalizeKey(track.title)}::${this.normalizeKey(artist)}`;
  }

  private isTrackSeen(track: Track): boolean {
    return this.shownTrackKeys.has(track.uid) || this.shownTrackKeys.has(this.trackDedupKey(track));
  }

  private markTrackSeen(track: Track): void {
    this.shownTrackKeys.add(track.uid);
    this.shownTrackKeys.add(this.trackDedupKey(track));
  }

  /**
   * 仅刷新首页「推荐歌单」与「热门歌曲」：
   * - 首次向内核预抽样 HOT_TRACK_FETCH_BATCH 首候选热歌，立即展示前 30 首；
   * - 余量存入 pendingTrackPool，供后续滑到底部时按每批 30 首丝滑续载；失败时保留旧数据。
   */
  private async loadHomeFeed(fromPullRefresh: boolean = false): Promise<void> {
    const enabled = this.enabledPlugins();
    this.loadedPluginSignature = enabled.map((p: PluginMeta) => p.id).join(',');
    if (enabled.length === 0) {
      this.feedTracks = [];
      this.feedSheets = [];
      this.sheetDataSource.replaceAll([]);
      this.trackDataSource.replaceAll([]);
      this.pendingTrackPool = [];
      this.shownTrackKeys.clear();
      this.hasMoreTracks = false;
      this.isRefreshing = false;
      return;
    }
    if (!fromPullRefresh) {
      this.loading = true;
    }
    try {
      const feed: HomeFeed = await WhaleCoreBridge.aggregateHomeFeed(this.HOT_TRACK_FETCH_BATCH, 30);
      this.shownTrackKeys.clear();
      const deduped: Track[] = [];
      for (let i = 0; i < feed.tracks.length; i++) {
        const t = feed.tracks[i];
        if (!this.isTrackSeen(t)) {
          this.markTrackSeen(t);
          deduped.push(t);
        }
      }
      const initialSlice = deduped.slice(0, this.HOT_TRACK_PAGE_SIZE);
      this.pendingTrackPool = deduped.slice(this.HOT_TRACK_PAGE_SIZE);
      // 保留已在列表里的曲目去重记录，把尚未展示的池中曲目从 shownTrackKeys 移出，待真正展示时再登记
      this.shownTrackKeys.clear();
      for (let i = 0; i < initialSlice.length; i++) {
        this.markTrackSeen(initialSlice[i]);
      }
      this.feedTracks = initialSlice;
      this.feedSheets = feed.sheets;
      this.sheetDataSource.replaceAll(feed.sheets);
      this.rebuildTrackDataSource();
      this.hasMoreTracks = deduped.length > 0;
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.loading = false;
      this.isRefreshing = false;
    }
  }

  /** 顶部下拉到达阈值触发：仅刷新推荐歌单与热门歌曲，不影响播放状态与其他页面。 */
  private handlePullRefresh(): void {
    if (this.loading) {
      this.isRefreshing = false;
      return;
    }
    this.isRefreshing = true;
    this.loadHomeFeed(true);
  }

  /**
   * 热门歌曲触底续载：每次固定追加 HOT_TRACK_PAGE_SIZE（30）首未展示过的新热门歌曲。
   * 优先消耗本地预抽样曲池，余量不足时自动向 Rust 内核轮换下一批热榜补池并跨批次去重。
   */
  private async loadMoreTracks(): Promise<void> {
    if (this.loading || this.isRefreshing || this.loadingMore || !this.hasMoreTracks) {
      return;
    }
    if (this.enabledPlugins().length === 0) {
      return;
    }
    const now = Date.now();
    if (now - this.lastLoadMoreMs < 450) {
      return;
    }
    this.lastLoadMoreMs = now;
    this.loadingMore = true;

    try {
      const nextBatch: Track[] = [];
      // 1. 先从本地预抽样曲池取出不重复歌曲
      while (this.pendingTrackPool.length > 0 && nextBatch.length < this.HOT_TRACK_PAGE_SIZE) {
        const candidate = this.pendingTrackPool.shift()!;
        if (!this.isTrackSeen(candidate)) {
          this.markTrackSeen(candidate);
          nextBatch.push(candidate);
        }
      }

      // 2. 曲池不足 30 首时，向内核请求下一轮热榜抽样（仅取歌曲，不动推荐歌单）
      let fetchedFromCore = false;
      if (nextBatch.length < this.HOT_TRACK_PAGE_SIZE) {
        fetchedFromCore = true;
        const extraFeed: HomeFeed = await WhaleCoreBridge.aggregateHomeFeed(this.HOT_TRACK_FETCH_BATCH, 1);
        for (let i = 0; i < extraFeed.tracks.length; i++) {
          const candidate = extraFeed.tracks[i];
          if (this.isTrackSeen(candidate)) {
            continue;
          }
          if (nextBatch.length < this.HOT_TRACK_PAGE_SIZE) {
            this.markTrackSeen(candidate);
            nextBatch.push(candidate);
          } else {
            this.pendingTrackPool.push(candidate);
          }
        }
      }

      if (!fetchedFromCore && nextBatch.length > 0) {
        // 本地曲池直出时留出 140ms 轻柔过渡，让底部加载指示自然出现并衔接新曲
        await new Promise<void>((resolve) => {
          setTimeout(() => resolve(), 140);
        });
      }

      if (nextBatch.length > 0) {
        this.feedTracks = this.feedTracks.concat(nextBatch);
        this.rebuildTrackDataSource();
      } else {
        this.hasMoreTracks = false;
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.loadingMore = false;
    }
  }

  private playFromFeed(track: Track): void {
    WhaleStore.get().playTrack(track, this.feedTracks);
  }

  private openSheet(sheet: MusicSheet): void {
    const param: SheetNavParam = {
      pluginId: sheet.plugin_id,
      title: sheet.title,
      coverUrl: sheet.cover_url,
      extraJson: sheet.extra_json,
      isTopList: false,
      preloadedSheet: sheet.tracks.length > 0 ? sheet : undefined
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
  }

  @Builder
  SheetCardBody(sheet: MusicSheet) {
    Column({ space: WhaleTheme.GAP_MD }) {
      G2Artwork({
        imageUrl: sheet.cover_url ?? '',
        fixedSize: this.sheetCardSize(),
        radius: WhaleTheme.RADIUS_SM,
        placeholderIcon: $r('sys.symbol.music_note_list'),
        iconSize: 32
      })

      // 固定标题区高度为 2 行基准（lineHeight 19 × 2 = 38vp），确保单行/双行名称的歌单卡片高度严格一致
      Column() {
        Text(sheet.title)
          .fontSize(WhaleTheme.BODY_M)
          .fontWeight(FontWeight.Medium)
          .lineHeight(19)
          .fontColor(WhaleTheme.TEXT_PRIMARY)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width(this.sheetCardSize())
      }
      .width(this.sheetCardSize())
      .height(38)
      .justifyContent(FlexAlign.Start)
      .alignItems(HorizontalAlign.Start)
    }
    .height(this.sheetCardSize() + 46)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      if (this.enabledPlugins().length === 0) {
        Column() {
          EmptyStateView({
            icon: $r('sys.symbol.music_fill'),
            title: '欢迎使用 WhaleMusic',
            subtitle: '请先在设置中启用平台或落雪音源，即可聚合发现全网好音乐',
            actionTitle: '前往设置',
            onAction: () => {
              const param: SettingsNavParam = { initialTab: 0 };
              this.navPathStack.pushPath({ name: 'Settings', param: param });
            }
          })
        }
        .width('100%')
        .layoutWeight(1)
        .padding({
          top: WhaleTheme.contentTopInset(this.topSafeVp),
          bottom: WhaleTheme.tabContentBottomInset(this.bottomSafeVp)
        })
        .justifyContent(FlexAlign.Center)
      } else if (this.loading && this.feedSheets.length === 0 && this.feedTracks.length === 0) {
        Scroll() {
          this.HomeSkeletonView()
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.TopStart)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      } else {
        Stack({ alignContent: Alignment.Top }) {
          Refresh({ refreshing: $$this.isRefreshing, builder: this.EmptyRefreshBuilder() }) {
            List({ scroller: this.scroller }) {
              // 1. 推荐歌单（横向 LazyForEach 封面卡片流）
              ListItem() {
                Column({ space: WhaleTheme.GAP_MD }) {
                  Row() {
                    Text($r('app.string.section_recommended_sheets'))
                      .fontSize(WhaleTheme.SUBTITLE_L)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(WhaleTheme.TEXT_PRIMARY)
                  }
                  .width('100%')
                  .height(26)
                  .padding({
                    left: WhaleTheme.pageMargin(this.breakpoint),
                    right: WhaleTheme.pageMargin(this.breakpoint)
                  })
                  .alignItems(VerticalAlign.Center)

                  if (!this.loading && this.feedSheets.length === 0) {
                    Column() {
                      G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 20 }) {
                        Text('暂无推荐歌单')
                          .fontSize(WhaleTheme.BODY_M)
                          .fontColor(WhaleTheme.TEXT_SECONDARY)
                      }
                    }
                    .padding({
                      left: WhaleTheme.pageMargin(this.breakpoint),
                      right: WhaleTheme.pageMargin(this.breakpoint)
                    })
                  } else {
                    List({ space: WhaleTheme.GAP_CARD }) {
                      LazyForEach(this.sheetDataSource, (sheet: MusicSheet) => {
                        ListItem() {
                          G2Card({
                            radius: WhaleTheme.RADIUS_MD,
                            cardWidth: this.sheetCardSize() + 16,
                            cardPadding: 8,
                            clickable: true,
                            onCardClick: () => {
                              this.openSheet(sheet);
                            }
                          }) {
                            this.SheetCardBody(sheet)
                          }
                        }
                        .width(this.sheetCardSize() + 16)
                        .accessibilityGroup(true)
                        .accessibilityText(sheet.title)
                      }, (sheet: MusicSheet) => `${sheet.plugin_id}_${sheet.raw_id}`)
                    }
                    .listDirection(Axis.Horizontal)
                    .width('100%')
                    .height(this.sheetCardSize() + 62)
                    .cachedCount(3)
                    .contentStartOffset(WhaleTheme.pageMargin(this.breakpoint))
                    .contentEndOffset(WhaleTheme.pageMargin(this.breakpoint))
                    .scrollBar(BarState.Off)
                    .edgeEffect(EdgeEffect.Spring)
                  }
                }
                .width('100%')
                .margin({ bottom: WhaleTheme.GAP_CARD })
              }

              // 2. 热门歌曲标题栏
              ListItem() {
                SubHeader({
                  primaryTitle: $r('app.string.section_hot_tracks'),
                  operationType: OperationType.BUTTON,
                  operationItem: this.feedTracks.length > 0
                    ? [
                        {
                          value: $r('app.string.action_play_all'),
                          action: () => {
                            if (this.feedTracks.length > 0) {
                              this.playFromFeed(this.feedTracks[0]);
                            }
                          }
                        }
                      ]
                    : []
                })
              }

              // 3. 热门歌曲虚拟化列表组（ListItemGroup + LazyForEach + ReactiveTrackRow）
              if (!this.loading && this.feedTracks.length === 0) {
                ListItem() {
                  Column() {
                    G2Card({ radius: WhaleTheme.RADIUS_MD, cardPadding: 24 }) {
                      Text('暂无榜单歌曲')
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_SECONDARY)
                    }
                  }
                  .padding({
                    left: WhaleTheme.pageMargin(this.breakpoint),
                    right: WhaleTheme.pageMargin(this.breakpoint)
                  })
                }
              } else {
                ListItemGroup() {
                  LazyForEach(this.trackDataSource, (entry: TrackListEntry, idx: number) => {
                    ListItem() {
                      Column() {
                        ReactiveTrackRow({
                          entry: entry,
                          onPlay: () => {
                            this.playFromFeed(entry.track);
                          }
                        })
                      }
                      .width('100%')
                      .padding({ left: 4, right: 4 })
                      .backgroundColor(WhaleTheme.SURFACE_CARD)
                      .borderRadius({
                        topLeft: idx === 0 ? WhaleTheme.RADIUS_MD : 0,
                        topRight: idx === 0 ? WhaleTheme.RADIUS_MD : 0,
                        bottomLeft: idx === this.feedTracks.length - 1 ? WhaleTheme.RADIUS_MD : 0,
                        bottomRight: idx === this.feedTracks.length - 1 ? WhaleTheme.RADIUS_MD : 0
                      })
                    }
                    .padding({
                      left: WhaleTheme.pageMargin(this.breakpoint),
                      right: WhaleTheme.pageMargin(this.breakpoint)
                    })
                  }, (entry: TrackListEntry, idx: number) => `${entry.track.uid}#${idx}`)
                }

                // 触底上滑续载提示脚栏
                ListItem() {
                  Row({ space: 8 }) {
                    if (this.loadingMore) {
                      LoadingProgress()
                        .width(16)
                        .height(16)
                        .color(WhaleTheme.ACCENT_PRIMARY)
                      Text('正在加载更多热门歌曲…')
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_SECONDARY)
                    } else if (this.hasMoreTracks) {
                      Text(`上滑加载更多（每次 ${this.HOT_TRACK_PAGE_SIZE} 首）`)
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_MUTED)
                    } else {
                      Text(`已展示全部 ${this.feedTracks.length} 首热门歌曲`)
                        .fontSize(WhaleTheme.BODY_S)
                        .fontColor(WhaleTheme.TEXT_MUTED)
                    }
                  }
                  .width('100%')
                  .height(40)
                  .margin({ top: 6 })
                  .justifyContent(FlexAlign.Center)
                  .alignItems(VerticalAlign.Center)
                  .accessibilityGroup(true)
                  .onClick(() => {
                    if (this.hasMoreTracks && !this.loadingMore) {
                      this.loadMoreTracks();
                    }
                  })
                }
              }

              ListItem() {
                Column().height(WhaleTheme.tabContentBottomInset(this.bottomSafeVp))
              }
            }
            .width('100%')
            .height('100%')
            .cachedCount(6)
            .contentStartOffset(Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 8)
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
            .onReachEnd(() => {
              this.loadMoreTracks();
            })
          }
          .width('100%')
          .height('100%')
          .refreshOffset(64)
          .pullToRefresh(true)
          .pullDownRatio(0.55)
          .onOffsetChange((offset: number) => {
            this.pullOffset = offset;
          })
          .onStateChange((state: RefreshStatus) => {
            this.refreshStatus = state;
          })
          .onRefreshing(() => {
            this.handlePullRefresh();
          })

          // 下拉刷新指示胶囊：精准锚定在 HdsTitleBar 正下方，统一纯半圆胶囊圆角（34vp / r=17vp），仅下拉超过 6vp 或刷新中显现
          if (this.pullOffset > 6 || this.isRefreshing) {
            Row({ space: 7 }) {
              if (this.isRefreshing || this.refreshStatus === RefreshStatus.Refresh) {
                LoadingProgress()
                  .width(15)
                  .height(15)
                  .color(WhaleTheme.ACCENT_PRIMARY)
                Text('正在刷新推荐…')
                  .fontSize(WhaleTheme.BODY_S)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
              } else if (this.refreshStatus === RefreshStatus.Done) {
                SymbolGlyph($r('sys.symbol.checkmark'))
                  .fontSize(14)
                  .fontColor([WhaleTheme.ACCENT_PRIMARY])
                Text('已刷新推荐')
                  .fontSize(WhaleTheme.BODY_S)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.ACCENT_PRIMARY)
              } else {
                SymbolGlyph($r('sys.symbol.chevron_down'))
                  .fontSize(14)
                  .fontColor([
                    this.refreshStatus === RefreshStatus.OverDrag
                      ? WhaleTheme.ACCENT_PRIMARY
                      : WhaleTheme.TEXT_SECONDARY
                  ])
                  .rotate({ angle: this.refreshStatus === RefreshStatus.OverDrag ? 180 : 0 })
                  .animation({ duration: 180, curve: Curve.EaseOut })
                Text(this.refreshStatus === RefreshStatus.OverDrag ? '松手刷新推荐' : '下拉刷新推荐')
                  .fontSize(WhaleTheme.BODY_S)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(
                    this.refreshStatus === RefreshStatus.OverDrag
                      ? WhaleTheme.ACCENT_PRIMARY
                      : WhaleTheme.TEXT_SECONDARY
                  )
              }
            }
            .height(34)
            .padding({ left: 14, right: 14 })
            .borderRadius(17)
            .backgroundColor(WhaleTheme.SURFACE_CARD)
            .border({ width: 0.5, color: WhaleTheme.CARD_BORDER })
            .shadow({ radius: 12, color: WhaleTheme.REFRESH_SHADOW, offsetY: 4 })
            .margin({ top: Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 12 })
            .opacity(this.isRefreshing ? 1 : Math.min(1, Math.max(0, (this.pullOffset - 6) / 34)))
            .translate({
              y: this.isRefreshing ? 0 : Math.min(8, Math.max(-10, (this.pullOffset - 46) * 0.3))
            })
            .hitTestBehavior(HitTestMode.None)
          }
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WhaleTheme.PAGE_BG)
  }
}
