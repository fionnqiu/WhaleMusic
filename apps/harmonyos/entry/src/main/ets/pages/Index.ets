import { SymbolGlyphModifier } from '@kit.ArkUI';
import { ImmersiveLight } from '../theme/ImmersiveLight';
import { WhaleStore } from '../state/WhaleStore';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { MiniPlayerBar } from '../components/MiniPlayerBar';
import { NowPlayingSheet } from '../components/NowPlayingSheet';
import { SheetDetailView, SheetNavParam } from '../components/SheetDetailView';
import { DiscoverView } from '../views/DiscoverView';
import { LibraryView } from '../views/LibraryView';
import { LibraryCategoryParam, LibraryCategoryView } from '../views/LibraryCategoryView';
import { DownloadsView } from '../views/DownloadsView';
import { SettingsNavParam, SettingsView } from '../views/SettingsView';

/**
 * HarmonyOS 7 (API 26) 主壳页面（100% 鸿蒙官方原生导航与页签组件）：
 * - 使用原生 `Navigation` `.title(..., { systemMaterial })` 与 `.menus(...)` 提供标题栏与右上角搜索/设置入口，
 *   并在首页展开原生 `Search` 时通过 `.hideTitleBar(true, true)` 平滑让位。
 * - 使用原生 `Tabs` + `BottomTabBarStyle.of(TabBarSymbol, title)` 渲染「首页」「我的」双页签，
 *   配合 `ImmersiveMaterial(THIN, colorInvert: false)` 呈现系统级沉浸光感与阻尼比 1 弹簧切换。
 */
@Entry
@Component
struct Index {
  @State private currentTabIndex: number = 0;
  @StorageLink('wm_showNowPlaying') showNowPlaying: boolean = false;
  @StorageLink('wm_homeSearchExpanded') isHomeSearchExpanded: boolean = false;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @Provide('navPathStack') navPathStack: NavPathStack = new NavPathStack();

  private tabsController: TabsController = new TabsController();

  // TabBarSymbol 在 SDK 中仅为结构化类型声明（无运行时构造函数），需以对象字面量传入 BottomTabBarStyle
  private createTabSymbol(normalIcon: Resource, selectedIcon: Resource): TabBarSymbol {
    return {
      normal: new SymbolGlyphModifier(normalIcon)
        .fontColor([ImmersiveLight.TEXT_SECONDARY])
        .fontSize(22),
      selected: new SymbolGlyphModifier(selectedIcon)
        .fontColor([ImmersiveLight.ACCENT_PRIMARY])
        .fontSize(22)
    } as TabBarSymbol;
  }

  private homeTabSymbol: TabBarSymbol = this.createTabSymbol(
    $r('sys.symbol.house'),
    $r('sys.symbol.house_fill')
  );
  private mineTabSymbol: TabBarSymbol = this.createTabSymbol(
    $r('sys.symbol.person'),
    $r('sys.symbol.person_fill')
  );

  // 原生 Navigation 右上角菜单项：首页显示「搜索」，我的显示「设置」
  private homeMenus: Array<NavigationMenuItem> = [
    {
      value: '搜索',
      symbolIcon: new SymbolGlyphModifier($r('sys.symbol.magnifyingglass')),
      action: () => {
        this.getUIContext().animateTo({ curve: ImmersiveLight.SPRING_TRANSITION }, () => {
          this.isHomeSearchExpanded = true;
        });
      }
    }
  ];

  private mineMenus: Array<NavigationMenuItem> = [
    {
      value: '设置',
      symbolIcon: new SymbolGlyphModifier($r('sys.symbol.gearshape')),
      action: () => {
        const param: SettingsNavParam = { initialTab: 0 };
        this.navPathStack.pushPath({ name: 'Settings', param: param });
      }
    }
  ];

  aboutToAppear(): void {
    WhaleStore.get().initialize();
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
    } else if (name === 'LibraryCategory') {
      NavDestination() {
        LibraryCategoryView({ param: param as LibraryCategoryParam })
      }
      .title((param as LibraryCategoryParam).title)
      .backgroundColor(ImmersiveLight.PAGE_BG)
    } else if (name === 'Downloads') {
      NavDestination() {
        DownloadsView()
      }
      .title('已下载与下载队列')
      .backgroundColor(ImmersiveLight.PAGE_BG)
    } else if (name === 'Settings') {
      NavDestination() {
        SettingsView({
          initialTab: param !== undefined ? ((param as SettingsNavParam).initialTab ?? 0) : 0
        })
      }
      .title('设置与音源')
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
            DiscoverView()
          }
          .tabBar(
            BottomTabBarStyle.of(this.homeTabSymbol, '首页')
              .labelStyle({
                selectedColor: ImmersiveLight.ACCENT_PRIMARY,
                unselectedColor: ImmersiveLight.TEXT_SECONDARY
              })
          )

          TabContent() {
            LibraryView()
          }
          .tabBar(
            BottomTabBarStyle.of(this.mineTabSymbol, '我的')
              .labelStyle({
                selectedColor: ImmersiveLight.ACCENT_PRIMARY,
                unselectedColor: ImmersiveLight.TEXT_SECONDARY
              })
          )
        }
        .vertical(this.breakpoint === 'lg')
        .barMode(BarMode.Fixed)
        .barHeight(58)
        .barBackgroundColor(ImmersiveLight.SURFACE_FLOATING)
        .barOverlap(this.breakpoint !== 'lg')
        .barFloatingStyle(
          this.breakpoint !== 'lg'
            ? {
                systemMaterial: ImmersiveLight.createThinMaterial(),
                barBottomMargin: Math.max(10, this.bottomSafeVp),
                barSideMargin: 44,
                adaptToHandedness: true
              }
            : undefined
        )
        .animationCurve(ImmersiveLight.SPRING_TRANSITION)
        .onChange((idx: number) => {
          this.currentTabIndex = idx;
          if (idx !== 0 && this.isHomeSearchExpanded) {
            this.isHomeSearchExpanded = false;
          }
        })
        .width('100%')
        .height('100%')
      }
      .title(this.currentTabIndex === 0 ? '首页' : '我的', {
        systemMaterial: ImmersiveLight.createUltraThinMaterial()
      })
      .titleMode(NavigationTitleMode.Mini)
      .hideBackButton(true)
      .menus(this.currentTabIndex === 0 ? this.homeMenus : this.mineMenus)
      .hideTitleBar(this.currentTabIndex === 0 && this.isHomeSearchExpanded, true)
      .navDestination(this.NavDestinationBuilder)
      .mode(NavigationMode.Stack)
      .padding({ top: this.topSafeVp })
      .width('100%')
      .height('100%')
      .backgroundColor(ImmersiveLight.PAGE_BG)

      // 悬浮迷你播控胶囊，避让底部双页签浮条
      Column() {
        MiniPlayerBar()
      }
      .width('100%')
      .padding({
        left: this.breakpoint === 'lg' ? 116 : 14,
        right: 14,
        bottom: this.breakpoint === 'lg' ? Math.max(20, this.bottomSafeVp + 10) : Math.max(82, this.bottomSafeVp + 70)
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
