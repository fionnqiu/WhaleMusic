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
import { SearchView } from './SearchView';
import { SettingsNavParam } from './SettingsView';

/**
 * 首页（发现内容 + 顶部搜索按钮一镜到底形变搜索栏）：
 * - 未展开搜索时，顶部右侧为沉浸光感搜索胶囊；点击后弹簧拉伸为完整搜索栏，下方平滑浮现四维搜索结果。
 * - 空音源状态直接引导推入「设置与音源」二级页，不占用独立底部页签。
 */
@Component
export struct DiscoverView {
  @StorageProp('wm_plugins') @Watch('onPluginsUpdated') plugins: PluginMeta[] = [];
  @StorageLink('wm_activePluginId') activePluginId: string = '';
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private isSearchExpanded: boolean = false;
  @State private searchQuery: string = '';
  @State private searchSubmitTick: number = 0;
  @State private searchBtnPressed: boolean = false;
  @State private pressedCardId: string = '';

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

  private expandSearch(): void {
    this.getUIContext().animateTo({ curve: ImmersiveLight.SPRING_TRANSITION }, () => {
      this.isSearchExpanded = true;
    });
  }

  private collapseSearch(): void {
    this.getUIContext().animateTo({ curve: ImmersiveLight.SPRING_TRANSITION }, () => {
      this.isSearchExpanded = false;
      this.searchQuery = '';
    });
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

  @Builder
  TopMorphBar() {
    Row({ space: 10 }) {
      if (!this.isSearchExpanded) {
        Row({ space: 10 }) {
          Image($r('app.media.whale_logo'))
            .width(28)
            .height(28)
            .borderRadius(7)
            .clip(true)
          Text('首页')
            .fontSize(26)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
        }
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: -10 })))

        Blank()

        // 独立搜索按钮：点击后一镜到底形变展开成完整搜索栏
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(17)
            .fontColor([ImmersiveLight.ACCENT_PRIMARY])
          Text('搜索')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
        }
        .height(38)
        .padding({ left: 14, right: 16 })
        .backgroundColor(ImmersiveLight.SURFACE_CARD)
        .systemMaterial(ImmersiveLight.createUltraThinMaterial())
        .borderRadius(19)
        .border({ width: 0.5, color: ImmersiveLight.DIVIDER })
        .scale({ x: this.searchBtnPressed ? 0.94 : 1, y: this.searchBtnPressed ? 0.94 : 1 })
        .animation({ curve: ImmersiveLight.SPRING_GESTURE })
        .onTouch((ev: TouchEvent) => {
          if (ev.type === TouchType.Down) {
            this.searchBtnPressed = true;
          } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
            this.searchBtnPressed = false;
          }
        })
        .onClick(() => {
          this.expandSearch();
        })
      } else {
        // 展开后的完整沉浸式搜索栏
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.magnifyingglass'))
            .fontSize(17)
            .fontColor([ImmersiveLight.ACCENT_PRIMARY])
          TextInput({ text: this.searchQuery, placeholder: '搜索歌曲、歌手、专辑或歌单' })
            .layoutWeight(1)
            .height(38)
            .backgroundColor(Color.Transparent)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
            .placeholderColor(ImmersiveLight.TEXT_MUTED)
            .enterKeyType(EnterKeyType.Search)
            .defaultFocus(true)
            .onChange((val: string) => {
              this.searchQuery = val;
            })
            .onSubmit(() => {
              this.searchSubmitTick++;
            })

          if (this.searchQuery.length > 0) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark'))
                .fontSize(12)
                .fontColor([ImmersiveLight.TEXT_SECONDARY])
            }
            .width(24)
            .height(24)
            .backgroundColor(ImmersiveLight.SURFACE_ELEVATED)
            .onClick(() => {
              this.searchQuery = '';
            })
          }
        }
        .layoutWeight(1)
        .height(40)
        .padding({ left: 14, right: 10 })
        .backgroundColor(ImmersiveLight.SURFACE_INPUT)
        .borderRadius(20)
        .border({ width: 1, color: ImmersiveLight.ACCENT_PRIMARY })
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.94, y: 0.96 })))

        Text('取消')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(ImmersiveLight.ACCENT_PRIMARY)
          .padding({ left: 4, right: 4, top: 8, bottom: 8 })
          .onClick(() => {
            this.collapseSearch();
          })
      }
    }
    .width('100%')
    .height(54)
    .padding({ left: 16, right: 16 })
    .backgroundColor(ImmersiveLight.SURFACE_FLOATING)
    .systemMaterial(ImmersiveLight.createUltraThinMaterial())
  }

  build() {
    Column() {
      this.TopMorphBar()

      if (this.isSearchExpanded) {
        Column() {
          SearchView({
            embedded: true,
            externalQuery: this.searchQuery,
            submitTick: this.searchSubmitTick
          })
        }
        .width('100%')
        .layoutWeight(1)
        .transition(
          TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 14 }))
            .animation({ curve: ImmersiveLight.SPRING_TRANSITION })
        )
      } else if (this.enabledPlugins().length === 0) {
        Column({ space: 14 }) {
          Image($r('app.media.whale_logo'))
            .width(72)
            .height(72)
            .borderRadius(18)
            .clip(true)
          Text('欢迎来到鲸音 WhaleMusic')
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
          Text('当前未启用音源插件。前往「设置与音源」导入兼容 MusicFree 的 .js 脚本或订阅链接，即可解锁榜单与全源搜索。')
            .fontSize(13)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
            .textAlign(TextAlign.Center)
            .constraintSize({ maxWidth: 300 })
          Button('前往配置音源')
            .height(40)
            .padding({ left: 26, right: 26 })
            .fontColor('#FFFFFF')
            .backgroundColor(ImmersiveLight.ACCENT_PRIMARY)
            .borderRadius(20)
            .onClick(() => {
              const param: SettingsNavParam = { initialTab: 0 };
              this.navPathStack.pushPath({ name: 'Settings', param: param });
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
                    .animation({ curve: ImmersiveLight.SPRING_GESTURE })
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
                .fontColor(ImmersiveLight.ACCENT_ROSE)
                .padding({ left: 16, right: 16 })
            }

            // 排行榜横向大卡片轮播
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
                    ForEach(group.items, (item: TopListItem, idx: number) => {
                      Column({ space: 6 }) {
                        if (item.cover_url && item.cover_url.length > 0) {
                          Image(item.cover_url)
                            .width(148)
                            .height(148)
                            .objectFit(ImageFit.Cover)
                            .borderRadius(14)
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
                          .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                          .borderRadius(14)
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
                      .scale({
                        x: this.pressedCardId === `top_${item.plugin_id}_${item.raw_id}` ? 0.96 : 1,
                        y: this.pressedCardId === `top_${item.plugin_id}_${item.raw_id}` ? 0.96 : 1
                      })
                      .animation({ curve: ImmersiveLight.SPRING_GESTURE })
                      .onTouch((ev: TouchEvent) => {
                        const key = `top_${item.plugin_id}_${item.raw_id}`;
                        if (ev.type === TouchType.Down) {
                          this.pressedCardId = key;
                        } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
                          this.pressedCardId = '';
                        }
                      })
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
                  ForEach(this.sheets, (sheet: MusicSheet, idx: number) => {
                    GridItem() {
                      Column({ space: 6 }) {
                        if (sheet.cover_url && sheet.cover_url.length > 0) {
                          Image(sheet.cover_url)
                            .width('100%')
                            .aspectRatio(1)
                            .objectFit(ImageFit.Cover)
                            .borderRadius(14)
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
                          .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                          .borderRadius(14)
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
                      .scale({
                        x: this.pressedCardId === `sh_${sheet.plugin_id}_${sheet.raw_id}` ? 0.96 : 1,
                        y: this.pressedCardId === `sh_${sheet.plugin_id}_${sheet.raw_id}` ? 0.96 : 1
                      })
                      .animation({ curve: ImmersiveLight.SPRING_GESTURE })
                      .onTouch((ev: TouchEvent) => {
                        const key = `sh_${sheet.plugin_id}_${sheet.raw_id}`;
                        if (ev.type === TouchType.Down) {
                          this.pressedCardId = key;
                        } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
                          this.pressedCardId = '';
                        }
                      })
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

            Blank().height(165)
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
