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
 * HarmonyOS 7 (API 26) 主壳页面：
 * - 底部仅保留「首页」「我的」两枚沉浸光感胶囊页签（`ImmersiveMaterial(THIN, colorInvert: false)`）。
 * - 隐藏根 Navigation 标题栏，由「首页」（顶部搜索形变栏）与「我的」（右上角设置按钮）各自呈现自定义顶栏。
 * - 二级页面通过 `NavDestinationBuilder` 推入，统一保留系统返回栏与沉浸光感层次。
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

  // 双页签选中态：柔光胶囊高亮 + 阻尼比 1 弹簧缩放，同时显式绑定自适应文字与图标色
  @Builder
  TabItemBuilder(index: number, normalIcon: Resource, activeIcon: Resource, title: string) {
    Column({ space: 2 }) {
      Column({ space: 2 }) {
        SymbolGlyph(this.currentTabIndex === index ? activeIcon : normalIcon)
          .fontSize(20)
          .fontColor([this.currentTabIndex === index ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_SECONDARY])
        Text(title)
          .fontSize(10)
          .fontWeight(this.currentTabIndex === index ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.currentTabIndex === index ? ImmersiveLight.ACCENT_PRIMARY : ImmersiveLight.TEXT_SECONDARY)
      }
      .padding({ left: 22, right: 22, top: 6, bottom: 6 })
      .backgroundColor(this.currentTabIndex === index ? ImmersiveLight.ACCENT_SOFT : Color.Transparent)
      .borderRadius(20)
      .scale({
        x: this.currentTabIndex === index ? 1.03 : 1,
        y: this.currentTabIndex === index ? 1.03 : 1
      })
      .animation({ curve: ImmersiveLight.SPRING_GESTURE })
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
          .tabBar(this.TabItemBuilder(0, $r('sys.symbol.house'), $r('sys.symbol.house_fill'), '首页'))

          TabContent() {
            LibraryView()
          }
          .tabBar(this.TabItemBuilder(1, $r('sys.symbol.person'), $r('sys.symbol.person_fill'), '我的'))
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
        })
        .width('100%')
        .height('100%')
      }
      .hideTitleBar(true)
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
