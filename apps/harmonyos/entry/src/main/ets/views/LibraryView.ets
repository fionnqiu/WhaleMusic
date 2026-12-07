import { OperationType, SubHeader } from '@kit.ArkUI';
import {
  DownloadTask,
  LocalTrack,
  Playlist,
  Track,
  WhaleCoreBridge
} from '../bridge/WhaleCoreBridge';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { SheetNavParam } from '../components/SheetDetailView';
import { LibraryCategoryParam, LibraryCategoryType } from './LibraryCategoryView';

/**
 * 「我的」一级主页面（100% 鸿蒙官方原生组件 + 全卡片化二级内容布局）：
 * - 顶部标题栏与右上角「设置」入口均由主壳原生 `Navigation.title()` + `.menus()` 接管，无自定义顶栏。
 * - 所有二级曲库入口（我喜欢的音乐、自建与导入歌单、最近播放、本地音乐、已下载与队列）均使用
 *   原生 `Button({ type: ButtonType.Normal, stateEffect: true })` 作为视觉卡片容器在 `Grid` 中平铺展示。
 * - 下方「我的歌单」区采用原生 `SubHeader`（`OperationType.TEXT_ARROW`）与原生 `Button` 方卡。
 */
@Component
export struct LibraryView {
  @StorageProp('wm_favorites') favorites: Track[] = [];
  @StorageProp('wm_playlists') playlists: Playlist[] = [];
  @StorageProp('wm_history') history: Track[] = [];
  @StorageProp('wm_localTracks') localTracks: LocalTrack[] = [];
  @StorageProp('wm_downloads') downloads: DownloadTask[] = [];
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @Consume('navPathStack') navPathStack: NavPathStack;

  @State private statusMsg: string = '';

  private gridColumnsTemplate(): string {
    if (this.breakpoint === 'lg') {
      return '1fr 1fr 1fr 1fr';
    }
    if (this.breakpoint === 'md') {
      return '1fr 1fr 1fr';
    }
    return '1fr 1fr';
  }

  private activeDownloadCount(): number {
    return this.downloads.filter((t) => t.state === 'downloading' || t.state === 'pending').length;
  }

  private completedDownloadCount(): number {
    return this.downloads.filter((t) => t.state === 'completed').length;
  }

  private downloadsSubtitle(): string {
    const active = this.activeDownloadCount();
    if (active > 0) {
      return `${active} 首正在下载`;
    }
    return `已保存 ${this.completedDownloadCount()} 首`;
  }

  private openCategory(category: LibraryCategoryType, title: string): void {
    const param: LibraryCategoryParam = { category: category, title: title };
    this.navPathStack.pushPath({ name: 'LibraryCategory', param: param });
  }

  private async openPlaylist(pl: Playlist): Promise<void> {
    try {
      const tracks = await WhaleCoreBridge.getPlaylistTracks(pl.id);
      const param: SheetNavParam = {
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
      this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
    } catch (err) {
      this.statusMsg = err instanceof Error ? err.message : String(err);
    }
  }

  @Builder
  HubCard(
    icon: Resource,
    iconTint: string | Resource,
    badgeBg: Resource,
    title: string,
    subtitle: string,
    onAction: () => void
  ) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 14 }) {
        Row() {
          Column() {
            SymbolGlyph(icon)
              .fontSize(20)
              .fontColor([iconTint])
          }
          .width(42)
          .height(42)
          .borderRadius(12)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(badgeBg)

          Blank()

          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14)
            .fontColor([ImmersiveLight.TEXT_MUTED])
        }
        .width('100%')

        Column({ space: 3 }) {
          Text(title)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(ImmersiveLight.TEXT_PRIMARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(subtitle)
            .fontSize(12)
            .fontColor(ImmersiveLight.TEXT_SECONDARY)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(ImmersiveLight.SURFACE_CARD)
    .borderRadius(ImmersiveLight.RADIUS_CARD)
    .border({ width: 0.5, color: ImmersiveLight.DIVIDER })
    .onClick(() => {
      onAction();
    })
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.statusMsg.length > 0) {
          Text(this.statusMsg)
            .fontSize(12)
            .fontColor(ImmersiveLight.ACCENT_ROSE)
            .padding({ left: 16, right: 16 })
        }

        // 全部二级曲库内容均以视觉卡片网格展示（不使用菜单栏行）
        Grid() {
          GridItem() {
            this.HubCard(
              $r('sys.symbol.heart_fill'),
              ImmersiveLight.ACCENT_ROSE,
              ImmersiveLight.CARD_ROSE_SOFT,
              '我喜欢的音乐',
              `${this.favorites.length} 首收藏`,
              () => {
                this.openCategory('favorites', '我喜欢的音乐');
              }
            )
          }

          GridItem() {
            this.HubCard(
              $r('sys.symbol.music_note_list'),
              ImmersiveLight.ACCENT_PRIMARY,
              ImmersiveLight.ACCENT_SOFT,
              '自建与导入歌单',
              `${this.playlists.length} 个歌单`,
              () => {
                this.openCategory('playlists', '自建与导入歌单');
              }
            )
          }

          GridItem() {
            this.HubCard(
              $r('sys.symbol.clock'),
              ImmersiveLight.ACCENT_AMBER,
              ImmersiveLight.CARD_AMBER_SOFT,
              '最近播放',
              `${this.history.length} 首足迹`,
              () => {
                this.openCategory('history', '最近播放');
              }
            )
          }

          GridItem() {
            this.HubCard(
              $r('sys.symbol.folder_fill'),
              ImmersiveLight.ACCENT_CYAN,
              ImmersiveLight.CARD_TEAL_SOFT,
              '本地音乐',
              `${this.localTracks.length} 首本地曲目`,
              () => {
                this.openCategory('local', '本地音乐');
              }
            )
          }

          GridItem() {
            this.HubCard(
              $r('sys.symbol.circle_and_arrow_down_fill'),
              ImmersiveLight.ACCENT_EMERALD,
              ImmersiveLight.CARD_EMERALD_SOFT,
              '已下载与队列',
              this.downloadsSubtitle(),
              () => {
                this.navPathStack.pushPath({ name: 'Downloads' });
              }
            )
          }
        }
        .columnsTemplate(this.gridColumnsTemplate())
        .columnsGap(12)
        .rowsGap(12)
        .padding({ left: 16, right: 16, top: 8 })

        // 原生 SubHeader + 自建歌单快捷卡片区
        Column({ space: 8 }) {
          SubHeader({
            primaryTitle: '我的歌单',
            operationType: OperationType.TEXT_ARROW,
            operationItem: [
              {
                value: '新建 / 导入',
                action: () => {
                  this.openCategory('playlists', '自建与导入歌单');
                }
              }
            ]
          })

          if (this.playlists.length === 0) {
            Column() {
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Row({ space: 14 }) {
                  Column() {
                    SymbolGlyph($r('sys.symbol.plus'))
                      .fontSize(22)
                      .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                  }
                  .width(52)
                  .height(52)
                  .borderRadius(14)
                  .justifyContent(FlexAlign.Center)
                  .backgroundColor(ImmersiveLight.ACCENT_SOFT)

                  Column({ space: 4 }) {
                    Text('创建你的第一张歌单')
                      .fontSize(15)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(ImmersiveLight.TEXT_PRIMARY)
                    Text('支持自建离线歌单，或粘贴外部歌单链接一键导入')
                      .fontSize(12)
                      .fontColor(ImmersiveLight.TEXT_SECONDARY)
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
              .padding(16)
              .backgroundColor(ImmersiveLight.SURFACE_CARD)
              .borderRadius(ImmersiveLight.RADIUS_CARD)
              .border({ width: 0.5, color: ImmersiveLight.DIVIDER })
              .onClick(() => {
                this.openCategory('playlists', '自建与导入歌单');
              })
            }
            .padding({ left: 16, right: 16 })
          } else {
            Grid() {
              ForEach(this.playlists, (pl: Playlist) => {
                GridItem() {
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Column({ space: 8 }) {
                      if (pl.cover_url && pl.cover_url.length > 0) {
                        Image(pl.cover_url)
                          .width('100%')
                          .aspectRatio(1.25)
                          .borderRadius(12)
                          .objectFit(ImageFit.Cover)
                          .clip(true)
                      } else {
                        Column() {
                          SymbolGlyph($r('sys.symbol.music_note_list'))
                            .fontSize(30)
                            .fontColor([ImmersiveLight.ACCENT_PRIMARY])
                        }
                        .width('100%')
                        .aspectRatio(1.25)
                        .borderRadius(12)
                        .justifyContent(FlexAlign.Center)
                        .backgroundColor(ImmersiveLight.ACCENT_SOFT)
                      }

                      Column({ space: 2 }) {
                        Text(pl.name)
                          .fontSize(14)
                          .fontWeight(FontWeight.Bold)
                          .fontColor(ImmersiveLight.TEXT_PRIMARY)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(`共 ${pl.track_count} 首歌曲`)
                          .fontSize(12)
                          .fontColor(ImmersiveLight.TEXT_SECONDARY)
                      }
                      .width('100%')
                      .alignItems(HorizontalAlign.Start)
                    }
                    .width('100%')
                  }
                  .width('100%')
                  .padding(12)
                  .backgroundColor(ImmersiveLight.SURFACE_CARD)
                  .borderRadius(ImmersiveLight.RADIUS_CARD)
                  .border({ width: 0.5, color: ImmersiveLight.DIVIDER })
                  .onClick(() => {
                    this.openPlaylist(pl);
                  })
                }
              }, (pl: Playlist) => `${pl.id}_${pl.track_count}`)
            }
            .columnsTemplate(this.gridColumnsTemplate())
            .columnsGap(12)
            .rowsGap(12)
            .padding({ left: 16, right: 16 })
          }
        }

        Blank().height(165)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
    .edgeEffect(EdgeEffect.Spring)
  }
}
