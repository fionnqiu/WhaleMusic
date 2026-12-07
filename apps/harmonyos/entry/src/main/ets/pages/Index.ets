import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { MiniPlayerBar } from '../components/MiniPlayerBar';
import { NowPlayingSheet } from '../components/NowPlayingSheet';
import { SheetDetailView, SheetNavParam } from '../components/SheetDetailView';
import { DiscoverView } from '../views/DiscoverView';
import { SearchView } from '../views/SearchView';
import { LibraryView } from '../views/LibraryView';
import { DownloadsView } from '../views/DownloadsView';
import { PluginsView } from '../views/PluginsView';
import { SettingsView } from '../views/SettingsView';

/**
 * HarmonyOS 7 (API 26) 主壳页面，参照 Apple Music 移动端布局：
 * - 5 枚精简底部页签（发现 / 搜索 / 曲库 / 音源 / 设置），下载管理归入「曲库」一级入口。
 * - 使用显式语义色 `@Builder TabItemBuilder` 搭配无反白 `ImmersiveMaterial(THIN)`，彻底避免浅色下白底白字问题。
 * - 悬浮胶囊 `MiniPlayerBar` 与全屏暗调 `NowPlayingSheet`（`ULTRA_THICK`）。
 */
@Entry
@Component
struct Index {
  @State private currentTabIndex: number = 0;
  @StorageLink('wm_showNowPlaying') showNowPlaying: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Provide('navPathStack') navPathStack: NavPathStack = new NavPathStack();

  private tabsController: TabsController = new TabsController();

  aboutToAppear(): void {
    WhaleStore.get().initialize();
  }

  private tabTitles: string[] = [
    '发现',
    '搜索',
    '曲库',
    '音源',
    '设置'
  ];

  // 自定义页签项显式绑定自适应文字与图标色，确保深浅色与沉浸材质层均保持清晰对比度
  @Builder
  TabItemBuilder(index: number, normalIcon: Resource, activeIcon: Resource, title: string) {
    Column({ space: 3 }) {
      SymbolGlyph(this.currentTabIndex === index ? activeIcon : normalIcon)
        .fontSize(21)
        .fontColor([this.currentTabIndex === index ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_SECONDARY])
      Text(title)
        .fontSize(10)
        .fontWeight(this.currentTabIndex === index ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.currentTabIndex === index ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_SECONDARY)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  NowPlayingSheetBuilder() {
    NowPlayingSheet()
  }

  @Builder
  NavDestinationBuilder(name: string, param: Object) {
    if (name === 'SheetDetail') {
      NavDestination() {
        SheetDetailView({ param: param as SheetNavParam })
      }
      .title((param as SheetNavParam).title)
      .backgroundColor(ImmersiveLight.PAGE_BG)
    } else if (name === 'Downloads') {
      NavDestination() {
        DownloadsView()
      }
      .title('下载管理')
      .backgroundColor(ImmersiveLight.PAGE_BG)
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Navigation(this.navPathStack) {
        Tabs({
          barPosition: this.breakpoint === 'lg' ? BarPosition.Start : BarPosition.End,
          index: this.currentTabIndex,
          controller: this.tabsController
        }) {
          TabContent() {
            DiscoverView({
              onJumpTab: (idx: number) => {
                this.currentTabIndex = idx;
                this.tabsController.changeIndex(idx);
              }
            })
          }
          .tabBar(this.TabItemBuilder(0, $r('sys.symbol.discover'), $r('sys.symbol.discover_fill'), '发现'))

          TabContent() {
            SearchView()
          }
          .tabBar(this.TabItemBuilder(1, $r('sys.symbol.magnifyingglass'), $r('sys.symbol.magnifyingglass'), '搜索'))

          TabContent() {
            LibraryView()
          }
          .tabBar(this.TabItemBuilder(2, $r('sys.symbol.music_note_list'), $r('sys.symbol.music_note_list_fill'), '曲库'))

          TabContent() {
            PluginsView()
          }
          .tabBar(this.TabItemBuilder(3, $r('sys.symbol.puzzle'), $r('sys.symbol.puzzle_fill'), '音源'))

          TabContent() {
            SettingsView()
          }
          .tabBar(this.TabItemBuilder(4, $r('sys.symbol.gearshape'), $r('sys.symbol.gearshape_fill'), '设置'))
        }
        .vertical(this.breakpoint === 'lg')
        .barMode(BarMode.Fixed)
        .barHeight(56)
        .barBackgroundColor(ImmersiveLight.SURFACE_FLOATING)
        .barOverlap(this.breakpoint !== 'lg')
        .barFloatingStyle(
          this.breakpoint !== 'lg'
            ? {
                systemMaterial: ImmersiveLight.createThinMaterial(),
                barBottomMargin: Math.max(10, this.bottomSafeVp),
                barSideMargin: 14,
                adaptToHandedness: true
              }
            : undefined
        )
        .animationCurve(ImmersiveLight.SPRING_TRANSITION)
        .onChange((idx: number) => {
          this.currentTabIndex = idx;
        })
        .width('100%')
        .height('100%')
      }
      .title(this.tabTitles[this.currentTabIndex], {
        systemMaterial: ImmersiveLight.createUltraThinMaterial()
      })
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .navDestination(this.NavDestinationBuilder)
      .mode(NavigationMode.Stack)
      .padding({ top: this.topSafeVp })
      .width('100%')
      .height('100%')
      .backgroundColor(ImmersiveLight.PAGE_BG)

      // Apple Music 风格悬浮迷你播控胶囊，避让底部页签安全间距
      Column() {
        MiniPlayerBar()
      }
      .width('100%')
      .padding({
        left: this.breakpoint === 'lg' ? 116 : 14,
        right: 14,
        bottom: this.breakpoint === 'lg' ? Math.max(20, this.bottomSafeVp + 10) : Math.max(78, this.bottomSafeVp + 66)
      })
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.PAGE_BG)
    .bindSheet($$this.showNowPlaying, this.NowPlayingSheetBuilder(), {
      height: SheetSize.LARGE,
      dragBar: true,
      showClose: false,
      systemMaterial: ImmersiveLight.createUltraThickMaterial(),
      onDisappear: () => {
        this.showNowPlaying = false;
      }
    })
  }
}
