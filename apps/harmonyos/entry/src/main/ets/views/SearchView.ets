import { fileIo } from '@kit.CoreFileKit';
import {
  ItemRestriction,
  SegmentButton,
  SegmentButtonOptions,
  SegmentButtonTextItem
} from '@kit.ArkUI';
import {
  AlbumItem,
  ArtistItem,
  MusicSheet,
  PluginMeta,
  SearchResult,
  SearchType,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { WhaleTheme } from '../theme/WhaleTheme';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { WhaleStore } from '../state/WhaleStore';
import { TrackRow } from '../components/TrackRow';
import { SheetNavParam } from '../components/SheetDetailView';
import { isBuiltinPlatformId, PlatformLogo, platformLogoResource } from '../components/PlatformLogo';
import { G2Artwork, G2Card, G2ClipBox } from '../components/G2Container';
import { EmptyStateView } from '../components/EmptyStateView';

/**
 * 搜索结果视图（HarmonyOS 7 沉浸光感 + G2 连续圆角重设计）：
 * - 保持 `searchAll` 全源聚合与跨源去重分页逻辑完全不变；
 * - 历史标签、歌手/专辑/歌单卡片均升级为无硬边框 G2 圆角容器；
 * - 结果列表直板机单列 / 折叠屏与平板自动双列（`lanes`），排序菜单接入 `THICK` 沉浸光感。
 */
@Component
export struct SearchView {
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @Prop embedded: boolean = false;
  @Prop @Watch('onExternalQueryChanged') externalQuery: string = '';
  @Prop @Watch('onExternalSubmitChanged') submitTick: number = 0;
  onSelectHistory: (keyword: string) => void = () => {};

  @State private query: string = '';
  @State private hasSearched: boolean = false;
  @State private searchHistory: string[] = [];
  @State private searchType: SearchType = 'music';
  @State @Watch('onTypeSegmentChanged') typeSelectedIndexes: number[] = [0];
  @State private sortSourceId: string = '';
  @State private page: number = 1;
  @State private isEnd: boolean = true;
  @State private loading: boolean = false;

  @State private tracks: Track[] = [];
  @State private artists: ArtistItem[] = [];
  @State private albums: AlbumItem[] = [];
  @State private sheets: MusicSheet[] = [];

  private searchTypes: SearchType[] = ['music', 'artist', 'album', 'sheet'];

  // 原生 SegmentButton 配置（支持单曲/歌手/专辑/歌单四维胶囊切换）
  @State private typeSegmentOptions: SegmentButtonOptions = SegmentButtonOptions.capsule({
    buttons: [
      { text: '单曲' },
      { text: '歌手' },
      { text: '专辑' },
      { text: '歌单' }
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
    this.loadSearchHistory();
    if (this.externalQuery.length > 0) {
      this.query = this.externalQuery;
    }
  }

  private historyFilePath(): string {
    const filesDir = AppStorage.get<string>('filesDir') ?? '';
    return filesDir.length > 0 ? `${filesDir}/search_history.json` : '';
  }

  private loadSearchHistory(): void {
    const path = this.historyFilePath();
    if (path.length === 0) {
      return;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return;
      }
      const raw = fileIo.readTextSync(path);
      const parsed: Object = JSON.parse(raw);
      if (Array.isArray(parsed)) {
        this.searchHistory = (parsed as string[]).filter((item) => typeof item === 'string' && item.trim().length > 0);
      }
    } catch (_err) {
      // Ignore unreadable history cache.
    }
  }

  private saveSearchHistory(): void {
    const path = this.historyFilePath();
    if (path.length === 0) {
      return;
    }
    try {
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(this.searchHistory));
      } finally {
        fileIo.closeSync(f.fd);
      }
    } catch (_err) {
      // Ignore write failures for non-critical history.
    }
  }

  private recordHistory(keyword: string): void {
    const clean = keyword.trim();
    if (clean.length === 0) {
      return;
    }
    const next = [clean].concat(this.searchHistory.filter((item: string) => item !== clean)).slice(0, 12);
    this.searchHistory = next;
    this.saveSearchHistory();
  }

  private clearHistory(): void {
    this.searchHistory = [];
    this.saveSearchHistory();
  }

  private selectHistoryKeyword(keyword: string): void {
    this.query = keyword;
    this.onSelectHistory(keyword);
    this.runSearch(true);
  }

  onTypeSegmentChanged(): void {
    if (this.typeSelectedIndexes.length > 0) {
      const idx = this.typeSelectedIndexes[0];
      if (idx >= 0 && idx < this.searchTypes.length && this.searchTypes[idx] !== this.searchType) {
        this.searchType = this.searchTypes[idx];
        if (this.hasSearched && this.query.trim().length > 0) {
          this.runSearch(true);
        }
      }
    }
  }

  onExternalQueryChanged(): void {
    this.query = this.externalQuery;
    if (this.externalQuery.trim().length === 0) {
      this.hasSearched = false;
      this.tracks = [];
      this.artists = [];
      this.albums = [];
      this.sheets = [];
    }
  }

  onExternalSubmitChanged(): void {
    if (this.submitTick > 0 && this.query.trim().length > 0) {
      this.runSearch(true);
    }
  }

  private enabledPlugins(): PluginMeta[] {
    return this.plugins.filter((p) => p.enabled);
  }

  private enabledBuiltinPlatforms(): PluginMeta[] {
    return this.plugins.filter((p) => p.enabled && p.source_kind === 'builtin_platform');
  }

  @Builder
  SortMenuBuilder() {
    Menu() {
      MenuItem({ content: '默认顺序' })
        .selected(this.sortSourceId.length === 0)
        .onClick(() => {
          this.sortSourceId = '';
          if (this.query.trim().length > 0) {
            this.runSearch(true);
          }
        })

      ForEach(this.enabledBuiltinPlatforms(), (p: PluginMeta) => {
        MenuItem({
          startIcon: platformLogoResource(p.id) ?? undefined,
          content: '优先'
        })
          .selected(this.sortSourceId === p.id)
          .onClick(() => {
            this.sortSourceId = p.id;
            if (this.query.trim().length > 0) {
              this.runSearch(true);
            }
          })
      }, (p: PluginMeta) => p.id)
    }
  }

  private totalCount(): number {
    return this.tracks.length + this.artists.length + this.albums.length + this.sheets.length;
  }

  /**
   * 全源聚合搜索：不再选择音源，直接查询所有已启用音源。
   * 第 N 页 = 各音源第 N 页合并去重；只要任一音源还有下一页即可继续加载。
   */
  private async runSearch(reset: boolean): Promise<void> {
    const trimmed = this.query.trim();
    if (trimmed.length === 0) {
      return;
    }
    if (this.enabledPlugins().length === 0) {
      WhaleStore.get().showError('请先在「我的 › 设置」中启用音源');
      return;
    }
    const targetPage = reset ? 1 : this.page + 1;
    this.hasSearched = true;
    this.recordHistory(trimmed);
    this.loading = true;
    try {
      const preferred = this.sortSourceId.length > 0 ? this.sortSourceId : undefined;
      const res: SearchResult = await WhaleCoreBridge.searchAll(
        trimmed,
        targetPage,
        this.searchType,
        preferred
      );
      this.page = targetPage;
      this.isEnd = res.is_end;
      if (reset) {
        this.tracks = res.tracks;
        this.artists = res.artists;
        this.albums = res.albums;
        this.sheets = res.sheets;
      } else {
        // 追加前再去重一次，防止某音源分页重叠导致同一项重复出现。
        const known = new Set<string>(this.tracks.map((t: Track) => t.uid));
        this.tracks = this.tracks.concat(res.tracks.filter((t: Track) => !known.has(t.uid)));
        this.artists = this.artists.concat(res.artists);
        this.albums = this.albums.concat(res.albums);
        this.sheets = this.sheets.concat(res.sheets);
      }
    } catch (err) {
      WhaleStore.get().showError(err instanceof Error ? err.message : String(err));
    } finally {
      this.loading = false;
    }
  }

  private openSheet(sheet: MusicSheet): void {
    const param: SheetNavParam = {
      pluginId: sheet.plugin_id,
      title: sheet.title,
      coverUrl: sheet.cover_url,
      extraJson: sheet.extra_json,
      isTopList: false,
      detailKind: 'sheet',
      preloadedSheet: sheet.tracks.length > 0 ? sheet : undefined
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
  }

  private openAlbum(album: AlbumItem): void {
    const param: SheetNavParam = {
      pluginId: album.plugin_id,
      title: album.title,
      coverUrl: album.artwork_url,
      extraJson: album.extra_json,
      isTopList: false,
      detailKind: 'album'
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
  }

  private openArtist(artist: ArtistItem): void {
    const param: SheetNavParam = {
      pluginId: artist.plugin_id,
      title: artist.name,
      coverUrl: artist.avatar_url,
      extraJson: artist.extra_json,
      isTopList: false,
      detailKind: 'artist'
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
  }

  build() {
    Column({ space: WhaleTheme.GAP_MD }) {
      Column({ space: WhaleTheme.GAP_MD }) {
        if (!this.embedded) {
          Column() {
            Search({ value: this.query, placeholder: '搜索歌曲、歌手、专辑或歌单' })
              .searchButton('搜索')
              .height(42)
              .borderRadius(WhaleTheme.RADIUS_LG)
              .backgroundColor(WhaleTheme.SURFACE_CARD)
              .caretStyle({ color: WhaleTheme.ACCENT_PRIMARY })
              .onChange((val: string) => {
                this.query = val;
                if (val.trim().length === 0) {
                  this.hasSearched = false;
                  this.tracks = [];
                  this.artists = [];
                  this.albums = [];
                  this.sheets = [];
                }
              })
              .onSubmit(() => {
                this.runSearch(true);
              })
          }
          .padding({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint),
            top: 8
          })
        }

        // 未执行真正搜索前不展示分类（单曲/歌手/专辑/歌单）和排序筛选
        if (this.hasSearched) {
          Column() {
            SegmentButton({
              options: this.typeSegmentOptions,
              selectedIndexes: $typeSelectedIndexes,
              enableStateAnimation: true
            })
          }
          .width('100%')
          .padding({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint)
          })
        }
      }

      if (this.hasSearched && this.enabledBuiltinPlatforms().length > 0) {
        Row({ space: 8 }) {
          Text(`共 ${this.totalCount()} 条结果`)
            .fontSize(WhaleTheme.BODY_S)
            .fontColor(WhaleTheme.TEXT_MUTED)
            .layoutWeight(1)

          G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Row({ space: 6 }) {
                if (this.sortSourceId.length > 0 && isBuiltinPlatformId(this.sortSourceId)) {
                  PlatformLogo({ platformId: this.sortSourceId, logoSize: 16 })
                  Text('优先')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(WhaleTheme.ACCENT_PRIMARY)
                } else {
                  Text('默认排序')
                    .fontSize(WhaleTheme.BODY_S)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(WhaleTheme.TEXT_PRIMARY)
                }
                SymbolGlyph($r('sys.symbol.chevron_down'))
                  .fontSize(12)
                  .fontColor([WhaleTheme.TEXT_SECONDARY])
              }
            }
            .height(WhaleTheme.TOUCH_MIN)
            .padding({ left: 14, right: 12 })
            .backgroundColor(WhaleTheme.SURFACE_CARD)
            .borderRadius(WhaleTheme.RADIUS_LG)
            .bindMenu(this.SortMenuBuilder(), {
              systemMaterial: WhaleTheme.createThickMaterial()
            })
          }
        }
        .width('100%')
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
      }

      if (!this.hasSearched) {
        if (this.searchHistory.length > 0) {
          Column({ space: WhaleTheme.GAP_CARD }) {
            Row() {
              Text('搜索历史')
                .fontSize(WhaleTheme.SUBTITLE_M)
                .fontWeight(FontWeight.Bold)
                .fontColor(WhaleTheme.TEXT_PRIMARY)
              Blank()
              Button('清空', { type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL })
                .height(WhaleTheme.TOUCH_MIN)
                .fontSize(WhaleTheme.BODY_S)
                .fontColor(WhaleTheme.TEXT_MUTED)
                .onClick(() => {
                  this.clearHistory();
                })
            }
            .width('100%')

            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(this.searchHistory, (kw: string) => {
                Column() {
                  G2ClipBox({ radius: WhaleTheme.RADIUS_LG }) {
                    Button({ type: ButtonType.Normal, stateEffect: true }) {
                      Text(kw)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .height(WhaleTheme.TOUCH_MIN)
                    .padding({ left: 16, right: 16 })
                    .backgroundColor(WhaleTheme.SURFACE_CARD)
                    .borderRadius(WhaleTheme.RADIUS_LG)
                    .onClick(() => {
                      this.selectHistoryKeyword(kw);
                    })
                  }
                }
                .margin({ right: 8, bottom: 8 })
              }, (kw: string) => kw)
            }
            .width('100%')
          }
          .width('100%')
          .padding({
            left: WhaleTheme.pageMargin(this.breakpoint),
            right: WhaleTheme.pageMargin(this.breakpoint),
            top: 8
          })
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        } else {
          Column() {
            EmptyStateView({
              icon: $r('sys.symbol.magnifyingglass'),
              title: '全源聚合搜索',
              subtitle: '输入关键词，同时检索全部已启用音乐平台的歌曲、歌手、专辑与歌单'
            })
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        }
      } else if (
        this.loading &&
        this.tracks.length === 0 &&
        this.artists.length === 0 &&
        this.albums.length === 0 &&
        this.sheets.length === 0
      ) {
        Column({ space: 10 }) {
          LoadingProgress().width(32).height(32).color(WhaleTheme.ACCENT_PRIMARY)
          Text('正在全源搜索…')
            .fontSize(WhaleTheme.BODY_M)
            .fontColor(WhaleTheme.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (
        this.tracks.length === 0 &&
        this.artists.length === 0 &&
        this.albums.length === 0 &&
        this.sheets.length === 0
      ) {
        Column() {
          EmptyStateView({
            icon: $r('sys.symbol.magnifyingglass'),
            title: this.enabledPlugins().length === 0 ? '请先启用音源' : '未找到相关结果',
            subtitle: this.enabledPlugins().length === 0
              ? '前往「我的 › 设置」开启平台或落雪音源后再搜索'
              : '可尝试更换关键词或切换筛选维度'
          })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
          if (this.searchType === 'music') {
            ForEach(this.tracks, (track: Track) => {
              ListItem() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: { left: 2, right: 2, top: 2, bottom: 2 }
                }) {
                  TrackRow({
                    track: track,
                    isActive: this.currentTrack?.uid === track.uid,
                    showDivider: false,
                    onPlay: () => {
                      WhaleStore.get().playTrack(track, this.tracks);
                    }
                  })
                }
              }
            }, (track: Track) => track.uid)
          } else if (this.searchType === 'artist') {
            ForEach(this.artists, (artist: ArtistItem) => {
              ListItem() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: 12,
                  clickable: true,
                  onCardClick: () => {
                    this.openArtist(artist);
                  }
                }) {
                  Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
                    G2Artwork({
                      imageUrl: artist.avatar_url ?? '',
                      fixedSize: 52,
                      isCircle: true,
                      placeholderIcon: $r('sys.symbol.person_fill'),
                      iconSize: 22
                    })

                    Column({ space: WhaleTheme.GAP_TEXT_V }) {
                      Text(artist.name)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Row({ space: 6 }) {
                        PlatformLogo({ platformId: artist.plugin_id, logoSize: 14 })
                        if (artist.works_num !== undefined) {
                          Text(`作品数 ${artist.works_num}`)
                            .fontSize(WhaleTheme.BODY_S)
                            .fontColor(WhaleTheme.TEXT_SECONDARY)
                        }
                      }
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(15)
                      .fontColor([WhaleTheme.TEXT_MUTED])
                  }
                  .width('100%')
                }
              }
            }, (a: ArtistItem) => `${a.plugin_id}_${a.raw_id}`)
          } else if (this.searchType === 'album') {
            ForEach(this.albums, (album: AlbumItem) => {
              ListItem() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: 12,
                  clickable: true,
                  onCardClick: () => {
                    this.openAlbum(album);
                  }
                }) {
                  Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
                    G2Artwork({
                      imageUrl: album.artwork_url ?? '',
                      fixedSize: 52,
                      radius: WhaleTheme.RADIUS_SM,
                      placeholderIcon: $r('sys.symbol.opticaldisc'),
                      iconSize: 24
                    })

                    Column({ space: WhaleTheme.GAP_TEXT_V }) {
                      Text(album.title)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Row({ space: 6 }) {
                        PlatformLogo({ platformId: album.plugin_id, logoSize: 14 })
                        Text(`${album.artist ?? '未知歌手'}${album.date ? ` · ${album.date}` : ''}`)
                          .fontSize(WhaleTheme.BODY_S)
                          .fontColor(WhaleTheme.TEXT_SECONDARY)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(15)
                      .fontColor([WhaleTheme.TEXT_MUTED])
                  }
                  .width('100%')
                }
              }
            }, (al: AlbumItem) => `${al.plugin_id}_${al.raw_id}`)
          } else {
            ForEach(this.sheets, (sheet: MusicSheet) => {
              ListItem() {
                G2Card({
                  radius: WhaleTheme.RADIUS_MD,
                  cardPadding: 12,
                  clickable: true,
                  onCardClick: () => {
                    this.openSheet(sheet);
                  }
                }) {
                  Row({ space: WhaleTheme.LIST_TRAILING_GAP }) {
                    G2Artwork({
                      imageUrl: sheet.cover_url ?? '',
                      fixedSize: 52,
                      radius: WhaleTheme.RADIUS_SM,
                      placeholderIcon: $r('sys.symbol.music_note_list'),
                      iconSize: 24
                    })

                    Column({ space: WhaleTheme.GAP_TEXT_V }) {
                      Text(sheet.title)
                        .fontSize(WhaleTheme.BODY_M)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(WhaleTheme.TEXT_PRIMARY)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Row({ space: 6 }) {
                        PlatformLogo({ platformId: sheet.plugin_id, logoSize: 14 })
                        if ((sheet.artist ?? '').length > 0) {
                          Text(sheet.artist ?? '')
                            .fontSize(WhaleTheme.BODY_S)
                            .fontColor(WhaleTheme.TEXT_SECONDARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .layoutWeight(1)
                        }
                      }
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(15)
                      .fontColor([WhaleTheme.TEXT_MUTED])
                  }
                  .width('100%')
                }
              }
            }, (sh: MusicSheet) => `${sh.plugin_id}_${sh.raw_id}`)
          }

          if (!this.isEnd) {
            ListItem() {
              G2ClipBox({ radius: WhaleTheme.RADIUS_LG, boxWidth: '100%' }) {
                Button(this.loading ? '正在加载更多…' : '加载更多')
                  .width('100%')
                  .height(44)
                  .fontSize(WhaleTheme.BODY_M)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.ACCENT_PRIMARY)
                  .backgroundColor(WhaleTheme.ACCENT_SOFT)
                  .borderRadius(WhaleTheme.RADIUS_LG)
                  .onClick(() => {
                    this.runSearch(false);
                  })
              }
            }
          }

          ListItem() {
            Column().height(WhaleTheme.tabContentBottomInset(this.bottomSafeVp))
          }
        }
        .lanes(this.breakpoint === 'sm' ? 1 : 2, WhaleTheme.GAP_CARD)
        .width('100%')
        .layoutWeight(1)
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.embedded ? Color.Transparent : WhaleTheme.PAGE_BG)
  }
}
