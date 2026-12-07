import {
  ChipGroup,
  ChipGroupItemOptions,
  ChipSize,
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
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';
import { TrackRow } from '../components/TrackRow';
import { SheetNavParam } from '../components/SheetDetailView';

/**
 * 搜索结果视图（100% 鸿蒙原生组件）：
 * - 音源筛选采用原生 `ChipGroup`（ULTRA_THIN 沉浸光感）。
 * - 四维搜索维度（单曲 / 歌手 / 专辑 / 歌单）采用原生 `SegmentButton`。
 * - 列表项（歌手/专辑/歌单）交互采用原生 `Button` 容器承接按压反馈与无障碍。
 */
@Component
export struct SearchView {
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageLink('wm_activePluginId') activePluginId: string = '';
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @Prop embedded: boolean = false;
  @Prop @Watch('onExternalQueryChanged') externalQuery: string = '';
  @Prop @Watch('onExternalSubmitChanged') submitTick: number = 0;

  @State private query: string = '';
  @State private searchType: SearchType = 'music';
  @State @Watch('onTypeSegmentChanged') typeSelectedIndexes: number[] = [0];
  @State private page: number = 1;
  @State private isEnd: boolean = true;
  @State private loading: boolean = false;
  @State private errorMsg: string = '';
  @State private toastMsg: string = '';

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
    fontColor: ImmersiveLight.TEXT_SECONDARY,
    selectedFontColor: '#FFFFFF',
    fontSize: 12,
    selectedFontSize: 12,
    fontWeight: FontWeight.Medium,
    selectedFontWeight: FontWeight.Bold,
    backgroundColor: ImmersiveLight.SURFACE_CARD,
    selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY
  });

  aboutToAppear(): void {
    if (this.externalQuery.length > 0) {
      this.query = this.externalQuery;
    }
  }

  onTypeSegmentChanged(): void {
    if (this.typeSelectedIndexes.length > 0) {
      const idx = this.typeSelectedIndexes[0];
      if (idx >= 0 && idx < this.searchTypes.length && this.searchTypes[idx] !== this.searchType) {
        this.searchType = this.searchTypes[idx];
        if (this.query.trim().length > 0) {
          this.runSearch(true);
        }
      }
    }
  }

  onExternalQueryChanged(): void {
    this.query = this.externalQuery;
    if (this.externalQuery.trim().length === 0) {
      this.tracks = [];
      this.artists = [];
      this.albums = [];
      this.sheets = [];
      this.errorMsg = '';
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

  private pluginChipItems(): ChipGroupItemOptions[] {
    return this.enabledPlugins().map((p: PluginMeta): ChipGroupItemOptions => {
      return { label: { text: p.name } };
    });
  }

  private selectedPluginIndex(): number {
    const enabled = this.enabledPlugins();
    const idx = enabled.findIndex((p: PluginMeta) => p.id === this.activePluginId);
    return idx >= 0 ? idx : 0;
  }

  private async runSearch(reset: boolean): Promise<void> {
    const trimmed = this.query.trim();
    if (trimmed.length === 0) {
      return;
    }
    if (this.activePluginId.length === 0) {
      const firstEnabled = this.enabledPlugins()[0];
      if (firstEnabled !== undefined) {
        this.activePluginId = firstEnabled.id;
      } else {
        this.errorMsg = '请先在「我的 › 设置」中安装并启用音源';
        return;
      }
    }
    const targetPage = reset ? 1 : this.page + 1;
    this.loading = true;
    this.errorMsg = '';
    try {
      const res: SearchResult = await WhaleCoreBridge.search(
        this.activePluginId,
        trimmed,
        targetPage,
        this.searchType
      );
      this.page = targetPage;
      this.isEnd = res.is_end;
      if (reset) {
        this.tracks = res.tracks;
        this.artists = res.artists;
        this.albums = res.albums;
        this.sheets = res.sheets;
      } else {
        this.tracks = this.tracks.concat(res.tracks);
        this.artists = this.artists.concat(res.artists);
        this.albums = this.albums.concat(res.albums);
        this.sheets = this.sheets.concat(res.sheets);
      }
    } catch (err) {
      this.errorMsg = err instanceof Error ? err.message : String(err);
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
      preloadedSheet: sheet.tracks.length > 0 ? sheet : undefined
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
  }

  build() {
    Column({ space: 8 }) {
      Column({ space: 8 }) {
        if (!this.embedded) {
          Column() {
            Search({ value: this.query, placeholder: '搜索歌曲、歌手、专辑或歌单' })
              .searchButton('搜索')
              .height(42)
              .backgroundColor(ImmersiveLight.SURFACE_INPUT)
              .onChange((val: string) => {
                this.query = val;
              })
              .onSubmit(() => {
                this.runSearch(true);
              })
          }
          .padding({ left: 16, right: 16, top: 8 })
        }

        if (this.enabledPlugins().length > 0) {
          ChipGroup({
            items: this.pluginChipItems(),
            itemStyle: {
              size: ChipSize.SMALL,
              backgroundColor: Color.Transparent,
              fontColor: ImmersiveLight.TEXT_PRIMARY,
              selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY,
              selectedFontColor: '#FFFFFF'
            },
            backgroundSystemMaterial: ImmersiveLight.createUltraThinMaterial(),
            selectedIndexes: [this.selectedPluginIndex()],
            multiple: false,
            chipGroupSpace: { itemSpace: 8, startSpace: 16, endSpace: 16 },
            chipGroupPadding: { top: 2, bottom: 2 },
            onChange: (indexes: Array<number>) => {
              const enabled = this.enabledPlugins();
              if (indexes.length > 0 && indexes[0] >= 0 && indexes[0] < enabled.length) {
                this.activePluginId = enabled[indexes[0]].id;
                if (this.query.trim().length > 0) {
                  this.runSearch(true);
                }
              }
            }
          })
        }

        Column() {
          SegmentButton({
            options: this.typeSegmentOptions,
            selectedIndexes: $typeSelectedIndexes,
            enableStateAnimation: true
          })
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      }

      if (this.toastMsg.length > 0) {
        Text(this.toastMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_EMERALD)
          .padding({ left: 16, right: 16 })
      }
      if (this.errorMsg.length > 0) {
        Text(this.errorMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_ROSE)
          .padding({ left: 16, right: 16 })
      }

      if (this.loading && this.tracks.length === 0 && this.artists.length === 0 && this.albums.length === 0 && this.sheets.length === 0) {
        Column({ space: 10 }) {
          LoadingProgress().width(32).height(32).color(ImmersiveLight.ACCENT_PRIMARY)
          Text('正在搜索...')
            .fontSize(13)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (
        this.tracks.length === 0 &&
        this.artists.length === 0 &&
        this.albums.length === 0 &&
        this.sheets.length === 0
      ) {
        Column({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(40)
            .fontColor([ImmersiveLight.ACCENT_PRIMARY])
          Text(this.enabledPlugins().length === 0 ? '请先在「我的 › 设置」中安装或启用音源' : '输入关键词后点击搜索开始全源检索')
            .fontSize(14)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 6 }) {
          if (this.searchType === 'music') {
            ForEach(this.tracks, (track: Track) => {
              ListItem() {
                TrackRow({
                  track: track,
                  isActive: this.currentTrack?.uid === track.uid,
                  onPlay: () => {
                    WhaleStore.get().playTrack(track, this.tracks);
                  },
                  onNotify: (msg: string) => {
                    this.toastMsg = msg;
                  }
                })
              }
            }, (track: Track) => track.uid)
          } else if (this.searchType === 'artist') {
            ForEach(this.artists, (artist: ArtistItem) => {
              ListItem() {
                Row({ space: 12 }) {
                  if (artist.avatar_url && artist.avatar_url.length > 0) {
                    Image(artist.avatar_url)
                      .width(52)
                      .height(52)
                      .borderRadius(26)
                      .objectFit(ImageFit.Cover)
                      .clip(true)
                  } else {
                    Column() {
                      SymbolGlyph($r('sys.symbol.person_fill'))
                        .fontSize(22)
                        .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                    }
                    .width(52)
                    .height(52)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                    .borderRadius(26)
                  }
                  Column({ space: 3 }) {
                    Text(artist.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text(artist.works_num !== undefined ? `作品数 ${artist.works_num}` : artist.plugin_id)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_CARD)
                .borderRadius(14)
              }
            }, (a: ArtistItem) => `${a.plugin_id}_${a.raw_id}`)
          } else if (this.searchType === 'album') {
            ForEach(this.albums, (album: AlbumItem) => {
              ListItem() {
                Row({ space: 12 }) {
                  if (album.artwork_url && album.artwork_url.length > 0) {
                    Image(album.artwork_url)
                      .width(52)
                      .height(52)
                      .borderRadius(8)
                      .objectFit(ImageFit.Cover)
                      .clip(true)
                  } else {
                    Column() {
                      SymbolGlyph($r('sys.symbol.opticaldisc'))
                        .fontSize(24)
                        .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                    }
                    .width(52)
                    .height(52)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                    .borderRadius(8)
                  }
                  Column({ space: 3 }) {
                    Text(album.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                      .maxLines(1)
                    Text(`${album.artist ?? '未知歌手'}${album.date ? ` · ${album.date}` : ''}`)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                      .maxLines(1)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_CARD)
                .borderRadius(14)
              }
            }, (al: AlbumItem) => `${al.plugin_id}_${al.raw_id}`)
          } else {
            ForEach(this.sheets, (sheet: MusicSheet) => {
              ListItem() {
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  Row({ space: 12 }) {
                    if (sheet.cover_url && sheet.cover_url.length > 0) {
                      Image(sheet.cover_url)
                        .width(52)
                        .height(52)
                        .borderRadius(8)
                        .objectFit(ImageFit.Cover)
                        .clip(true)
                    } else {
                      Column() {
                        SymbolGlyph($r('sys.symbol.music_note_list'))
                          .fontSize(24)
                          .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                      }
                      .width(52)
                      .height(52)
                      .justifyContent(FlexAlign.Center)
                      .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                      .borderRadius(8)
                    }
                    Column({ space: 3 }) {
                      Text(sheet.title)
                        .fontSize(15)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(ImmersiveLight.TEXT_PRIMARY)
                        .maxLines(1)
                      Text(sheet.artist ?? sheet.plugin_id)
                        .fontSize(12)
                        .fontColor(ImmersiveLight.TEXT_SECONDARY)
                        .maxLines(1)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    SymbolGlyph($r('sys.symbol.chevron_right'))
                      .fontSize(15)
                      .fontColor([ImmersiveLight.TEXT_MUTED])
                  }
                  .width('100%')
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_CARD)
                .borderRadius(14)
                .onClick(() => {
                  this.openSheet(sheet);
                })
              }
            }, (sh: MusicSheet) => `${sh.plugin_id}_${sh.raw_id}`)
          }

          if (!this.isEnd) {
            ListItem() {
              Button(this.loading ? '正在加载更多...' : '加载更多')
                .width('100%')
                .height(38)
                .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                .onClick(() => {
                  this.runSearch(false);
                })
            }
          }

          ListItem() {
            Column().height(160)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 12, right: 12 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
