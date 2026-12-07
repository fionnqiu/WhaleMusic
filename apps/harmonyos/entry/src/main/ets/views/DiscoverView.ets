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
 * 发现页（Apple Music 编辑式布局）：
 * - 音源切换胶囊
 * - 排行榜横向滚动方卡轮播
 * - 推荐歌单标签筛选与双列自适应方卡网格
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
          SymbolGlyph($r('sys.symbol.music_note_list'))
            .fontSize(48)
            .fontColor([ImmersiveLight.ACCENT_PRIMARY])
          Text('尚未启用任何音源插件')
            .fontSize(19)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
          Text('WhaleMusic 采用纯本地空壳设计。前往「音源」页面导入兼容 MusicFree 的 JS 脚本或订阅链接，即可探索榜单与歌单。')
            .fontSize(13)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 300 })
          Button('前往音源中心')
            .height(40)
            .padding({ left: 24, right: 24 })
            .fontColor('#FFFFFF')
            .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
            .borderRadius(20)
            .onClick(() => {
              if (this.onJumpTab !== undefined) {
                this.onJumpTab(3);
              }
            })
        }
        .width('100%')
        .layoutWeight(1)
        .padding(24)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column({ space: 20 }) {
            // 音源胶囊切换条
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
                        : ImmersiveLight.SURFACE_CARD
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
                LoadingProgress().width(22).height(22).color(ImmersiveLight.ACCENT_PRIMARY)
                Text('正在加载榜单与推荐歌单...')
                  .fontSize(13)
                  .fontColor(ImmersiveLight.TEXT_SECONDARY)
              }
              .padding({ left: 16, right: 16 })
            }

            if (this.errorMsg.length > 0) {
              Text(this.errorMsg)
                .fontSize(12)
                .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                .padding({ left: 16, right: 16 })
            }

            // 排行榜横向大卡片轮播（Apple Music 风格）
            ForEach(this.topGroups, (group: TopListGroup) => {
              Column({ space: 10 }) {
                Text(group.title)
                  .fontSize(20)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  .padding({ left: 16, right: 16 })
                  .width('100%')

                Scroll() {
                  Row({ space: 12 }) {
                    ForEach(group.items, (item: TopListItem) => {
                      Column({ space: 6 }) {
                        if (item.cover_url && item.cover_url.length > 0) {
                          Image(item.cover_url)
                            .width(148)
                            .height(148)
                            .objectFit(ImageFit.Cover)
                            .borderRadius(12)
                            .clip(true)
                        } else {
                          Column() {
                            SymbolGlyph($r('sys.symbol.discover_fill'))
                              .fontSize(36)
                              .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                          }
                          .width(148)
                          .height(148)
                          .justifyContent(FlexAlign.Center)
                          .backgroundColor(ImmersiveLight.SURFACE_CARD)
                          .borderRadius(12)
                          .clip(true)
                        }
                        Text(item.title)
                          .fontSize(14)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(ImmersiveLight.TEXT_PRIMARY)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .width(148)
                        if (item.description && item.description.length > 0) {
                          Text(item.description)
                            .fontSize(12)
                            .fontColor(ImmersiveLight.TEXT_SECONDARY)
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .width(148)
                        }
                      }
                      .alignItems(HorizontalAlign.Start)
                      .onClick(() => {
                        this.openTopList(item);
                      })
                    }, (item: TopListItem, idx: number) => `${item.plugin_id}_${item.raw_id}_${idx}`)
                  }
                  .padding({ left: 16, right: 16 })
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring)
              }
            }, (group: TopListGroup) => group.title)

            // 推荐歌单区
            if (this.tags.length > 0 || this.sheets.length > 0) {
              Column({ space: 12 }) {
                Row() {
                  Text('推荐歌单')
                    .fontSize(20)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(ImmersiveLight.TEXT_PRIMARY)
                  Blank()
                  Button('刷新')
                    .height(28)
                    .fontSize(12)
                    .fontColor(ImmersiveLight.ACCENT_PRIMARY)
                    .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                    .onClick(() => {
                      this.loadDiscover(this.activePluginId);
                    })
                }
                .width('100%')
                .padding({ left: 16, right: 16 })

                if (this.tags.length > 0) {
                  Scroll() {
                    Row({ space: 8 }) {
                      Button('全部')
                        .height(30)
                        .fontSize(12)
                        .fontColor(this.selectedTagId === '' ? '#FFFFFF' : ImmersiveLight.TEXT_SECONDARY)
                        .backgroundColor(
                          this.selectedTagId === '' ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.SURFACE_CARD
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
                            this.selectedTagId === tag.id ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.SURFACE_CARD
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
                      Column({ space: 6 }) {
                        if (sheet.cover_url && sheet.cover_url.length > 0) {
                          Image(sheet.cover_url)
                            .width('100%')
                            .aspectRatio(1)
                            .objectFit(ImageFit.Cover)
                            .borderRadius(12)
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
                          .backgroundColor(ImmersiveLight.SURFACE_CARD)
                          .borderRadius(12)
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
                      .alignItems(HorizontalAlign.Start)
                      .onClick(() => {
                        this.openSheet(sheet);
                      })
                    }
                  }, (sheet: MusicSheet, idx: number) => `${sheet.plugin_id}_${sheet.raw_id}_${idx}`)
                }
                .columnsTemplate(this.gridColumnsTemplate())
                .columnsGap(12)
                .rowsGap(14)
                .padding({ left: 16, right: 16 })
              }
            }

            Blank().height(160)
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
    .backgroundColor(ImmersiveLight.PAGE_BG)
  }
}
