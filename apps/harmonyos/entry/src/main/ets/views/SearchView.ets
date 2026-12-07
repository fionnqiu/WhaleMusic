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
 * Unified Search view supporting Music, Artist, Album, and Sheet queries across enabled plugins.
 */
@Component
export struct SearchView {
  @StorageProp('wm_plugins') plugins: PluginMeta[] = [];
  @StorageLink('wm_activePluginId') activePluginId: string = '';
  @StorageProp('wm_currentTrack') currentTrack: Track | null = null;
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private query: string = '';
  @State private searchType: SearchType = 'music';
  @State private page: number = 1;
  @State private isEnd: boolean = true;
  @State private loading: boolean = false;
  @State private errorMsg: string = '';
  @State private toastMsg: string = '';

  @State private tracks: Track[] = [];
  @State private artists: ArtistItem[] = [];
  @State private albums: AlbumItem[] = [];
  @State private sheets: MusicSheet[] = [];

  private enabledPlugins(): PluginMeta[] {
    return this.plugins.filter((p) => p.enabled);
  }

  private async runSearch(reset: boolean): Promise<void> {
    const trimmed = this.query.trim();
    if (trimmed.length === 0 || this.activePluginId.length === 0) {
      return;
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
    Column({ space: 10 }) {
      Column({ space: 10 }) {
        Search({ value: this.query, placeholder: 'Search songs, artists, albums, sheets...' })
          .searchButton('Search')
          .height(42)
          .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
          .onChange((val: string) => {
            this.query = val;
          })
          .onSubmit(() => {
            this.runSearch(true);
          })

        // Plugin pills
        if (this.enabledPlugins().length > 0) {
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.enabledPlugins(), (p: PluginMeta) => {
                Button(p.name)
                  .height(30)
                  .fontSize(12)
                  .fontColor(this.activePluginId === p.id ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY)
                  .backgroundColor(
                    this.activePluginId === p.id ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                  )
                  .onClick(() => {
                    this.activePluginId = p.id;
                    if (this.query.trim().length > 0) {
                      this.runSearch(true);
                    }
                  })
              }, (p: PluginMeta) => p.id)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }

        // Search Type pills
        Row({ space: 8 }) {
          ForEach(['music', 'artist', 'album', 'sheet'] as SearchType[], (st: SearchType) => {
            Button(st.charAt(0).toUpperCase() + st.slice(1))
              .height(30)
              .fontSize(12)
              .layoutWeight(1)
              .fontColor(this.searchType === st ? '#FFFFFF' : ImmersiveLight.TEXT_SECONDARY)
              .backgroundColor(
                this.searchType === st ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.SURFACE_CARD_LIGHT
              )
              .onClick(() => {
                this.searchType = st;
                if (this.query.trim().length > 0) {
                  this.runSearch(true);
                }
              })
          }, (st: SearchType) => st)
        }
        .width('100%')
      }
      .padding({ left: 16, right: 16, top: 8 })

      if (this.errorMsg.length > 0) {
        Text(this.errorMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_ROSE)
          .padding({ left: 16, right: 16 })
      } else if (this.toastMsg.length > 0) {
        Text(this.toastMsg)
          .fontSize(12)
          .fontColor(ImmersiveLight.ACCENT_EMERALD)
          .padding({ left: 16, right: 16 })
      }

      if (this.loading && this.tracks.length === 0 && this.artists.length === 0 && this.albums.length === 0 && this.sheets.length === 0) {
        Column({ space: 10 }) {
          LoadingProgress().width(32).height(32).color(ImmersiveLight.ACCENT_PRIMARY)
          Text('Searching...')
            .fontSize(13)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List({ space: 10 }) {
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
                      .width(48)
                      .height(48)
                      .objectFit(ImageFit.Cover)
                      .borderRadius(24)
                      .clip(true)
                  } else {
                    Column() {
                      SymbolGlyph($r('sys.symbol.person_crop_circle_fill_1'))
                        .fontSize(26)
                        .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                    }
                    .width(48)
                    .height(48)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                    .borderRadius(24)
                  }
                  Column({ space: 2 }) {
                    Text(artist.name)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text(
                      artist.works_num !== undefined
                        ? `${artist.works_num} works · ${artist.plugin_id}`
                        : artist.plugin_id
                    )
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Text('Search Songs')
                    .fontSize(12)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
                .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                .onClick(() => {
                  this.query = artist.name;
                  this.searchType = 'music';
                  this.runSearch(true);
                })
              }
            }, (a: ArtistItem, idx: number) => `${a.plugin_id}_${a.raw_id}_${idx}`)
          } else if (this.searchType === 'album') {
            ForEach(this.albums, (album: AlbumItem) => {
              ListItem() {
                Row({ space: 12 }) {
                  if (album.artwork_url && album.artwork_url.length > 0) {
                    Image(album.artwork_url)
                      .width(52)
                      .height(52)
                      .objectFit(ImageFit.Cover)
                      .borderRadius(ImmersiveLight.RADIUS_SMALL)
                      .clip(true)
                  } else {
                    Column() {
                      SymbolGlyph($r('sys.symbol.music_fill'))
                        .fontSize(22)
                        .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                    }
                    .width(52)
                    .height(52)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                    .borderRadius(ImmersiveLight.RADIUS_SMALL)
                  }
                  Column({ space: 2 }) {
                    Text(album.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text(`${album.artist ?? 'Unknown'} ${album.date ? '· ' + album.date : ''}`)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
                .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                .onClick(() => {
                  this.query = `${album.title} ${album.artist ?? ''}`.trim();
                  this.searchType = 'music';
                  this.runSearch(true);
                })
              }
            }, (al: AlbumItem, idx: number) => `${al.plugin_id}_${al.raw_id}_${idx}`)
          } else {
            ForEach(this.sheets, (sheet: MusicSheet) => {
              ListItem() {
                Row({ space: 12 }) {
                  if (sheet.cover_url && sheet.cover_url.length > 0) {
                    Image(sheet.cover_url)
                      .width(52)
                      .height(52)
                      .objectFit(ImageFit.Cover)
                      .borderRadius(ImmersiveLight.RADIUS_SMALL)
                      .clip(true)
                  } else {
                    Column() {
                      SymbolGlyph($r('sys.symbol.music_note_list'))
                        .fontSize(22)
                        .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                    }
                    .width(52)
                    .height(52)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                    .borderRadius(ImmersiveLight.RADIUS_SMALL)
                  }
                  Column({ space: 2 }) {
                    Text(sheet.title)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text(`${sheet.artist ?? sheet.plugin_id}`)
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  SymbolGlyph($r('sys.symbol.chevron_right'))
                    .fontSize(16)
                    .fontColor([ImmersiveLight.TEXT_MUTED])
                }
                .width('100%')
                .padding(12)
                .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
                .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                .onClick(() => {
                  this.openSheet(sheet);
                })
              }
            }, (s: MusicSheet, idx: number) => `${s.plugin_id}_${s.raw_id}_${idx}`)
          }

          if (!this.isEnd) {
            ListItem() {
              Row() {
                Button(this.loading ? 'Loading...' : 'Load More')
                  .height(36)
                  .fontSize(13)
                  .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                  .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                  .onClick(() => {
                    this.runSearch(false);
                  })
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
            }
          }

          ListItem() {
            Column().height(150)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
  }
}
