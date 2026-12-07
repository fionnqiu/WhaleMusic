import {
  MusicSheet,
  PluginMeta,
  RecommendTag,
  TopListGroup,
  TopListItem,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { SheetNavParam } from '../components/SheetDetailView';

/**
 * Discover view: TopLists and Recommended Sheets per enabled plugin,
 * adapting grid columns across sm/md/lg breakpoints with spring edge effects.
 */
@Component
export struct DiscoverView {
  @StorageProp('wm_plugins') @Watch('onPluginsUpdated') plugins: PluginMeta[] = [];
  @StorageLink('wm_activePluginId') activePluginId: string = '';
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @Consume('navPathStack') navPathStack: NavPathStack;
  onJumpTab?: (index: number) => void;

  @State private topGroups: TopListGroup[] = [];
  @State private tags: RecommendTag[] = [];
  @State private selectedTagId: string = '';
  @State private sheets: MusicSheet[] = [];
  @State private loading: boolean = false;
  @State private errorMsg: string = '';
  @State private loadedPluginId: string = '';

  aboutToAppear(): void {
    if (this.activePluginId.length > 0) {
      this.loadDiscover(this.activePluginId);
    }
  }

  onPluginsUpdated(): void {
    if (this.activePluginId.length > 0 && this.loadedPluginId !== this.activePluginId) {
      this.loadDiscover(this.activePluginId);
    }
  }

  private enabledPlugins(): PluginMeta[] {
    return this.plugins.filter((p) => p.enabled);
  }

  private gridColumnsTemplate(): string {
    if (this.breakpoint === 'lg') {
      return '1fr 1fr 1fr 1fr';
    }
    if (this.breakpoint === 'md') {
      return '1fr 1fr 1fr';
    }
    return '1fr 1fr';
  }

  private async loadDiscover(pluginId: string): Promise<void> {
    if (pluginId.length === 0) {
      return;
    }
    this.loading = true;
    this.errorMsg = '';
    this.loadedPluginId = pluginId;
    try {
      const topPromise = WhaleCoreBridge.getTopLists(pluginId).catch(() => [] as TopListGroup[]);
      const tagsPromise = WhaleCoreBridge.getRecommendSheetTags(pluginId).catch(() => [] as RecommendTag[]);
      const sheetsPromise = WhaleCoreBridge.getRecommendSheets(
        pluginId,
        this.selectedTagId.length > 0 ? this.selectedTagId : undefined,
        1
      ).catch(() => [] as MusicSheet[]);

      const results = await Promise.all([topPromise, tagsPromise, sheetsPromise]);
      this.topGroups = results[0];
      this.tags = results[1];
      this.sheets = results[2];
    } catch (err) {
      this.errorMsg = err instanceof Error ? err.message : String(err);
    } finally {
      this.loading = false;
    }
  }

  private async loadSheetsByTag(tagId: string): Promise<void> {
    this.selectedTagId = tagId;
    if (this.activePluginId.length === 0) {
      return;
    }
    try {
      this.sheets = await WhaleCoreBridge.getRecommendSheets(
        this.activePluginId,
        tagId.length > 0 ? tagId : undefined,
        1
      );
    } catch (err) {
      this.errorMsg = err instanceof Error ? err.message : String(err);
    }
  }

  private openTopList(item: TopListItem): void {
    const param: SheetNavParam = {
      pluginId: item.plugin_id,
      title: item.title,
      coverUrl: item.cover_url,
      extraJson: item.extra_json,
      isTopList: true
    };
    this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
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
    Column() {
      if (this.enabledPlugins().length === 0) {
        Column({ space: 14 }) {
          SymbolGlyph($r('sys.symbol.puzzle'))
            .fontSize(44)
            .fontColor([ImmersiveLight.ACCENT_PRIMARY])
          Text('No Music Plugins Active')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
          Text('Install a MusicFree-compatible JS plugin or add a subscription in the Plugins tab to explore charts and playlists.')
            .fontSize(13)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 320 })
          Button('Open Plugins Manager')
            .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
            .onClick(() => {
              if (this.onJumpTab !== undefined) {
                this.onJumpTab(4);
              }
            })
        }
        .width('100%')
        .layoutWeight(1)
        .padding(24)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column({ space: 16 }) {
            // Plugin source pills
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.enabledPlugins(), (plugin: PluginMeta) => {
                  Button(plugin.name)
                    .height(34)
                    .fontSize(13)
                    .fontColor(
                      this.activePluginId === plugin.id ? '#FFFFFF' : ImmersiveLight.TEXT_PRIMARY
                    )
                    .backgroundColor(
                      this.activePluginId === plugin.id
                        ? ImmersiveLight.ACCENT_PRIMARY
                        : ImmersiveLight.SURFACE_CARD_LIGHT
                    )
                    .borderRadius(17)
                    .onClick(() => {
                      this.activePluginId = plugin.id;
                      this.selectedTagId = '';
                      this.loadDiscover(plugin.id);
                    })
                }, (plugin: PluginMeta) => plugin.id)
              }
              .padding({ left: 16, right: 16 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)

            if (this.loading) {
              Row({ space: 10 }) {
                LoadingProgress().width(24).height(24).color(ImmersiveLight.ACCENT_PRIMARY)
                Text('Refreshing charts & curated sheets...')
                  .fontSize(13)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
              }
              .padding({ left: 16, right: 16 })
            }

            if (this.errorMsg.length > 0) {
              Text(this.errorMsg)
                .fontSize(12)
                .fontColor(ImmersiveLight.ACCENT_ROSE)
                .padding({ left: 16, right: 16 })
            }

            // Recommended Tags + Sheets
            if (this.tags.length > 0 || this.sheets.length > 0) {
              Column({ space: 10 }) {
                Row() {
                  Text('Recommended Sheets')
                    .fontSize(18)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Blank()
                  Button('Refresh')
                    .height(28)
                    .fontSize(12)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                    .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                    .onClick(() => {
                      this.loadDiscover(this.activePluginId);
                    })
                }
                .width('100%')
                .padding({ left: 16, right: 16 })

                if (this.tags.length > 0) {
                  Scroll() {
                    Row({ space: 8 }) {
                      Button('All')
                        .height(30)
                        .fontSize(12)
                        .fontColor(this.selectedTagId === '' ? '#FFFFFF' : ImmersiveLight.TEXT_SECONDARY)
                        .backgroundColor(
                          this.selectedTagId === '' ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                        )
                        .onClick(() => {
                          this.loadSheetsByTag('');
                        })

                      ForEach(this.tags, (tag: RecommendTag) => {
                        Button(tag.title)
                          .height(30)
                          .fontSize(12)
                          .fontColor(
                            this.selectedTagId === tag.id ? '#FFFFFF' : ImmersiveLight.TEXT_SECONDARY
                          )
                          .backgroundColor(
                            this.selectedTagId === tag.id ? ImmersiveLight.ACCENT_PRIMARY : '#10000000'
                          )
                          .onClick(() => {
                            this.loadSheetsByTag(tag.id);
                          })
                      }, (tag: RecommendTag) => tag.id)
                    }
                    .padding({ left: 16, right: 16 })
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .edgeEffect(EdgeEffect.Spring)
                }

                Grid() {
                  ForEach(this.sheets, (sheet: MusicSheet) => {
                    GridItem() {
                      Column({ space: 8 }) {
                        if (sheet.cover_url && sheet.cover_url.length > 0) {
                          Image(sheet.cover_url)
                            .width('100%')
                            .aspectRatio(1)
                            .objectFit(ImageFit.Cover)
                            .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                            .clip(true)
                        } else {
                          Column() {
                            SymbolGlyph($r('sys.symbol.music_note_list'))
                              .fontSize(32)
                              .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                          }
                          .width('100%')
                          .aspectRatio(1)
                          .justifyContent(FlexAlign.Center)
                          .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                          .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                          .clip(true)
                        }
                        Text(sheet.title)
                          .fontSize(13)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(ImmersiveLight.TEXT_PRIMARY)
                          .maxLines(2)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width('100%')
                      }
                      .padding(10)
                      .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
                      .borderRadius(ImmersiveLight.RADIUS_CARD)
                      .clip(true)
                      .onClick(() => {
                        this.openSheet(sheet);
                      })
                    }
                  }, (sheet: MusicSheet, idx: number) => `${sheet.plugin_id}_${sheet.raw_id}_${idx}`)
                }
                .columnsTemplate(this.gridColumnsTemplate())
                .columnsGap(12)
                .rowsGap(12)
                .padding({ left: 16, right: 16 })
              }
            }

            // TopLists
            ForEach(this.topGroups, (group: TopListGroup) => {
              Column({ space: 10 }) {
                Text(group.title)
                  .fontSize(18)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .padding({ left: 16, right: 16 })
                  .width('100%')

                Grid() {
                  ForEach(group.items, (item: TopListItem) => {
                    GridItem() {
                      Row({ space: 10 }) {
                        if (item.cover_url && item.cover_url.length > 0) {
                          Image(item.cover_url)
                            .width(56)
                            .height(56)
                            .objectFit(ImageFit.Cover)
                            .borderRadius(ImmersiveLight.RADIUS_SMALL)
                            .clip(true)
                        } else {
                          Column() {
                            SymbolGlyph($r('sys.symbol.discover_fill'))
                              .fontSize(22)
                              .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                          }
                          .width(56)
                          .height(56)
                          .justifyContent(FlexAlign.Center)
                          .backgroundColor(ImmersiveLight.SURFACE_TINT_LIGHT)
                          .borderRadius(ImmersiveLight.RADIUS_SMALL)
                        }
                        Column({ space: 3 }) {
                          Text(item.title)
                            .fontSize(14)
                            .fontWeight(FontWeight.Medium)
                            .fontColor(ImmersiveLight.TEXT_PRIMARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                          if (item.description && item.description.length > 0) {
                            Text(item.description)
                              .fontSize(11)
                              .fontColor(ImmersiveLight.TEXT_SECONDARY)
                              .maxLines(2)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                          }
                        }
                        .layoutWeight(1)
                        .alignItems(HorizontalAlign.Start)
                      }
                      .width('100%')
                      .padding(10)
                      .backgroundColor(ImmersiveLight.SURFACE_CARD_LIGHT)
                      .borderRadius(ImmersiveLight.RADIUS_ARTWORK)
                      .clip(true)
                      .onClick(() => {
                        this.openTopList(item);
                      })
                    }
                  }, (item: TopListItem, idx: number) => `${item.plugin_id}_${item.raw_id}_${idx}`)
                }
                .columnsTemplate(this.breakpoint === 'sm' ? '1fr' : '1fr 1fr')
                .columnsGap(12)
                .rowsGap(10)
                .padding({ left: 16, right: 16 })
              }
            }, (group: TopListGroup) => group.title)

            Blank().height(150)
          }
          .padding({ top: 10 })
        }
        .width('100%')
        .layoutWeight(1)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
  }
}
