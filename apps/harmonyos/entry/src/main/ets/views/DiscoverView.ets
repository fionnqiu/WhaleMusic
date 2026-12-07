import { ChipGroup, ChipGroupItemOptions, ChipSize, OperationType, SubHeader } from '@kit.ArkUI';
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
 * 首页（100% 鸿蒙官方原生组件实现）：
 * - 顶部栏与右上角搜索入口由主壳原生 `Navigation.title()` + `.menus()` 驱动；点击后标题栏让位，
 *   由原生 `Search` 组件 + 原生文本 `Button('取消')` 与内嵌四维 `SearchView` 承接检索。
 * - 音源切换、歌单标签筛选使用原生 `ChipGroup`（开启沉浸光感 `ULTRA_THIN`）；
 * - 榜单与推荐歌单分组标题使用原生 `SubHeader`；卡片交互使用原生 `Button({ type: ButtonType.Normal, stateEffect: true })`。
 */
@Component
export struct DiscoverView {
  @StorageProp('wm_plugins') @Watch('onPluginsUpdated') plugins: PluginMeta[] = [];
  @StorageLink('wm_activePluginId') activePluginId: string = '';
  @StorageLink('wm_homeSearchExpanded') isSearchExpanded: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private searchQuery: string = '';
  @State private searchSubmitTick: number = 0;

  @State private topGroups: TopListGroup[] = [];
  @State private tags: RecommendTag[] = [];
  @State private selectedTagId: string = '';
  @State private sheets: MusicSheet[] = [];
  @State private loading: boolean = false;
  @State private errorMsg: string = '';
  @State private loadedPluginId: string = '';

  private searchController: SearchController = new SearchController();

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

  private collapseSearch(): void {
    this.searchController.stopEditing();
    this.getUIContext().animateTo({ curve: ImmersiveLight.SPRING_TRANSITION }, () => {
      this.isSearchExpanded = false;
      this.searchQuery = '';
    });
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

  private tagChipItems(): ChipGroupItemOptions[] {
    const list: ChipGroupItemOptions[] = [{ label: { text: '全部' } }];
    for (let i = 0; i < this.tags.length; i++) {
      list.push({ label: { text: this.tags[i].title } });
    }
    return list;
  }

  private selectedTagIndex(): number {
    if (this.selectedTagId.length === 0) {
      return 0;
    }
    const idx = this.tags.findIndex((t: RecommendTag) => t.id === this.selectedTagId);
    return idx >= 0 ? idx + 1 : 0;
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
      if (this.isSearchExpanded) {
        Column({ space: 6 }) {
          Row({ space: 6 }) {
            Search({
              value: this.searchQuery,
              placeholder: '搜索歌曲、歌手、专辑或歌单',
              controller: this.searchController
            })
              .searchButton('搜索')
              .cancelButton({ style: CancelButtonStyle.INPUT })
              .height(40)
              .layoutWeight(1)
              .backgroundColor(ImmersiveLight.SURFACE_INPUT)
              .fontColor(ImmersiveLight.TEXT_PRIMARY)
              .placeholderColor(ImmersiveLight.TEXT_MUTED)
              .defaultFocus(true)
              .onChange((val: string) => {
                this.searchQuery = val;
              })
              .onSubmit((val: string) => {
                this.searchQuery = val;
                this.searchSubmitTick++;
              })

            Button('取消', { type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL })
              .height(40)
              .fontSize(14)
              .fontColor(ImmersiveLight.ACCENT_PRIMARY)
              .onClick(() => {
                this.collapseSearch();
              })
          }
          .width('100%')
          .padding({ left: 16, right: 12, top: 8, bottom: 2 })

          Column() {
            SearchView({
              embedded: true,
              externalQuery: this.searchQuery,
              submitTick: this.searchSubmitTick
            })
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width('100%')
        .layoutWeight(1)
        .transition(
          TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 12 }))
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
          Column({ space: 12 }) {
            // 原生 ChipGroup 音源切换条（启用 ULTRA_THIN 沉浸光感背板）
            if (this.enabledPlugins().length > 0) {
              ChipGroup({
                items: this.pluginChipItems(),
                itemStyle: {
                  size: ChipSize.NORMAL,
                  backgroundColor: Color.Transparent,
                  fontColor: ImmersiveLight.TEXT_PRIMARY,
                  selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY,
                  selectedFontColor: '#FFFFFF'
                },
                backgroundSystemMaterial: ImmersiveLight.createUltraThinMaterial(),
                selectedIndexes: [this.selectedPluginIndex()],
                multiple: false,
                chipGroupSpace: { itemSpace: 8, startSpace: 16, endSpace: 16 },
                chipGroupPadding: { top: 8, bottom: 4 },
                onChange: (indexes: Array<number>) => {
                  const enabled = this.enabledPlugins();
                  if (indexes.length > 0 && indexes[0] >= 0 && indexes[0] < enabled.length) {
                    const picked = enabled[indexes[0]];
                    if (picked.id !== this.activePluginId) {
                      this.activePluginId = picked.id;
                      this.selectedTagId = '';
                      this.loadDiscover(picked.id);
                    }
                  }
                }
              })
            }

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

            // 排行榜（原生 SubHeader + 原生 Button 卡片容器）
            ForEach(this.topGroups, (group: TopListGroup) => {
              Column({ space: 6 }) {
                SubHeader({
                  primaryTitle: group.title
                })

                Scroll() {
                  Row({ space: 12 }) {
                    ForEach(group.items, (item: TopListItem, idx: number) => {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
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
                      }
                      .padding(0)
                      .backgroundColor(Color.Transparent)
                      .borderRadius(14)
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

            // 推荐歌单区（原生 SubHeader + 原生 ChipGroup 标签筛选 + 原生 Button 方卡网格）
            if (this.tags.length > 0 || this.sheets.length > 0) {
              Column({ space: 6 }) {
                SubHeader({
                  primaryTitle: '推荐歌单',
                  operationType: OperationType.BUTTON,
                  operationItem: [
                    {
                      value: '刷新',
                      action: () => {
                        this.loadDiscover(this.activePluginId);
                      }
                    }
                  ]
                })

                if (this.tags.length > 0) {
                  ChipGroup({
                    items: this.tagChipItems(),
                    itemStyle: {
                      size: ChipSize.SMALL,
                      backgroundColor: Color.Transparent,
                      fontColor: ImmersiveLight.TEXT_SECONDARY,
                      selectedBackgroundColor: ImmersiveLight.ACCENT_PRIMARY,
                      selectedFontColor: '#FFFFFF'
                    },
                    backgroundSystemMaterial: ImmersiveLight.createUltraThinMaterial(),
                    selectedIndexes: [this.selectedTagIndex()],
                    multiple: false,
                    chipGroupSpace: { itemSpace: 8, startSpace: 16, endSpace: 16 },
                    chipGroupPadding: { top: 2, bottom: 6 },
                    onChange: (indexes: Array<number>) => {
                      if (indexes.length > 0) {
                        const chosen = indexes[0];
                        if (chosen === 0) {
                          this.loadSheetsByTag('');
                        } else if (chosen - 1 < this.tags.length) {
                          this.loadSheetsByTag(this.tags[chosen - 1].id);
                        }
                      }
                    }
                  })
                }

                Grid() {
                  ForEach(this.sheets, (sheet: MusicSheet, idx: number) => {
                    GridItem() {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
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
                      }
                      .width('100%')
                      .padding(0)
                      .backgroundColor(Color.Transparent)
                      .borderRadius(14)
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
