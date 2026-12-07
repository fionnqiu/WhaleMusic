import { SymbolGlyphModifier } from '@kit.ArkUI';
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
 * Root HarmonyOS 7 (API 26) WhaleMusic shell.
 * Combines `Navigation` + floating Immersive Light `THIN` bottom `Tabs` (or left rail on `lg` screens)
 * + floating `MiniPlayerBar` + `bindSheet` `NowPlayingSheet` (`ULTRA_THICK`).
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
    'Discover',
    'Search',
    'Library',
    'Downloads',
    'Plugins',
    'Settings'
  ];

  private makeTabBarStyle(normalIcon: Resource, activeIcon: Resource, title: string): BottomTabBarStyle {
    return BottomTabBarStyle.of(
      {
        normal: new SymbolGlyphModifier(normalIcon),
        selected: new SymbolGlyphModifier(activeIcon)
      },
      title
    );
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
      .backgroundColor(ImmersiveLight.SURFACE_BG_LIGHT)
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
          .tabBar(this.makeTabBarStyle($r('sys.symbol.discover'), $r('sys.symbol.discover_fill'), 'Discover'))

          TabContent() {
            SearchView()
          }
          .tabBar(this.makeTabBarStyle($r('sys.symbol.magnifyingglass'), $r('sys.symbol.magnifyingglass'), 'Search'))

          TabContent() {
            LibraryView()
          }
          .tabBar(this.makeTabBarStyle($r('sys.symbol.music_note_list'), $r('sys.symbol.music_note_list_fill'), 'Library'))

          TabContent() {
            DownloadsView()
          }
          .tabBar(this.makeTabBarStyle($r('sys.symbol.circle_and_arrow_down'), $r('sys.symbol.circle_and_arrow_down_fill'), 'Downloads'))

          TabContent() {
            PluginsView()
          }
          .tabBar(this.makeTabBarStyle($r('sys.symbol.puzzle'), $r('sys.symbol.puzzle_fill'), 'Plugins'))

          TabContent() {
            SettingsView()
          }
          .tabBar(this.makeTabBarStyle($r('sys.symbol.gearshape'), $r('sys.symbol.gearshape_fill'), 'Settings'))
        }
        .vertical(this.breakpoint === 'lg')
        .barMode(BarMode.Fixed)
        .barOverlap(this.breakpoint !== 'lg')
        .barFloatingStyle(
          this.breakpoint !== 'lg'
            ? {
                systemMaterial: ImmersiveLight.createThinMaterial(),
                barBottomMargin: Math.max(12, this.bottomSafeVp),
                barSideMargin: 12,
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
      .backgroundColor(ImmersiveLight.SURFACE_BG_LIGHT)

      // Floating Immersive Light MiniPlayer capsule positioned above the floating bottom tab bar
      Column() {
        MiniPlayerBar()
      }
      .width('100%')
      .padding({
        left: this.breakpoint === 'lg' ? 116 : 16,
        right: 16,
        bottom: this.breakpoint === 'lg' ? Math.max(20, this.bottomSafeVp + 10) : Math.max(82, this.bottomSafeVp + 68)
      })
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(ImmersiveLight.SURFACE_BG_LIGHT)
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
