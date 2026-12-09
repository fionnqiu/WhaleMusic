import { ComponentContent, curves } from '@kit.ArkUI';
import {
  HdsNavDestination,
  HdsNavDestinationTitleMode,
  HdsNavigation,
  HdsNavigationMenuItemOptions,
  HdsNavigationTitleBarOptions,
  HdsNavigationTitleMode,
  ScrollEffectType
} from '@kit.UIDesignKit';
import { AppBreakpoint } from '../entryability/EntryAbility';
import { AppMaterialLevel, WhaleTheme } from '../theme/WhaleTheme';
import { WhaleStore } from '../state/WhaleStore';
import { MiniPlayerBar } from '../components/MiniPlayerBar';
import { NowPlayingSheet } from '../components/NowPlayingSheet';
import { SheetDetailView, SheetNavParam } from '../components/SheetDetailView';
import { DiscoverView } from '../views/DiscoverView';
import { LibraryView } from '../views/LibraryView';
import { SearchView } from '../views/SearchView';
import { LibraryCategoryParam, LibraryCategoryView } from '../views/LibraryCategoryView';
import { LocalDownloadsParam, LocalDownloadsView } from '../views/LocalDownloadsView';
import {
  AppearanceComponentParam,
  ComponentMaterialDetailView,
  SettingsNavParam,
  SettingsSectionParam,
  SettingsSectionView,
  SettingsView
} from '../views/SettingsView';

@Builder
function buildSplitPlaceholder() {
  Column({ space: 12 }) {
    SymbolGlyph($r('sys.symbol.music_note_list'))
      .fontSize(48)
      .fontColor([$r('app.color.text_muted')])
      .accessibilityLevel('no')
    Text('选择歌单或歌曲开始收听')
      .fontSize(WhaleTheme.BODY_M)
      .fontColor($r('app.color.text_secondary'))
  }
  .width('100%')
  .height('100%')
  .justifyContent(FlexAlign.Center)
  .alignItems(HorizontalAlign.Center)
  .backgroundColor(WhaleTheme.PAGE_BG)
}

/**
 * HarmonyOS 7 (API 26) 主壳页面：
 * - 顶部：HDS `HdsNavigation` / `HdsNavDestination` 提供 `IMMERSIVE_GRADIENT_BLUR` 滚动渐变模糊标题栏
 *   与系统级沉浸光感圆形菜单/返回按钮；首页展开原生 `Search` 时平滑让位。
 * - 底部：使用隐藏原生栏位的 ArkUI `Tabs` + 根层挂载一体式居中悬浮 Dock（「首页 | 播控 | 我的」），
 *   进入歌单等音乐二级页时平滑收窄为居中纯播控胶囊；
 * - 材质：一体式 Dock 与标题栏均走沉浸光感材质，半模态走 `ULTRA_THICK` + `OFFSCREEN`，均不启用 colorInvert。
 */
@Entry
@Component
struct Index {
  // 默认进入「我的」页面（tab 1）
  @State private currentTabIndex: number = 1;
  // 双页同轨连续滑移进度（0 = 首页，1 = 我的），支持随时打断反向切换且全程不露白底
  @State private tabStageP: number = 1;
  @State private isTabSwitching: boolean = false;
  @State private activeNavRoute: string = '';
  @State private bgOpenP: number = 0;
  // 真实底部播控台独立显隐轨道（1 = 清晰显现，0 = 隐藏），与上层播放页卡片溶解曲线精准衔接
  @State private dockRevealP: number = 1;
  // 统一全屏搜索浮层形变进度（0 = 顶栏搜索圆形按钮；1 = 展开搜索栏 + 当前页下沉隐去）
  @State private searchOpenP: number = 0;
  // 胶囊末段与原生顶栏圆钮无缝交叉淡出透明度（仅在贴合 40×40 圆钮前夕淡出，消除卸载瞬间的边框跳变）
  @State private searchPillOpacity: number = 1;
  @State private searchMounted: boolean = false;
  @State private searchOriginTab: number = 1;
  @State private searchQuery: string = '';
  @State private searchSubmitTick: number = 0;
  // 歌单内顶部悬浮搜索浮层形变进度（0 = 歌单顶栏右上角搜索圆形按钮；1 = 歌单顶部悬浮搜索胶囊）
  @State private sheetSearchOpenP: number = 0;
  @State private sheetSearchPillOpacity: number = 1;
  @State private sheetSearchMounted: boolean = false;
  @State private isSheetSearchOpen: boolean = false;
  @State private sheetSearchQuery: string = '';
  @State private hostW: number = 390;
  @State private hostH: number = 844;
  // 多选模式进入时底部 Dock 向下缩小收起并消失的进度（0 = 正常显示，1 = 完全收起消失）
  @State private selectionDockP: number = 0;
  @StorageProp('wm_playerDragP') @Watch('onPlayerDragPChanged') playerDragP: number = -1;
  @StorageLink('wm_showNowPlaying') @Watch('onShowNowPlayingChanged') showNowPlaying: boolean = false;
  @StorageLink('wm_homeSearchExpanded') isGlobalSearchOpen: boolean = false;
  @StorageProp('wm_jumpHomeSearchTick') @Watch('onJumpHomeSearch') jumpHomeSearchTick: number = 0;
  @StorageProp('wm_sheetSelectionMode') @Watch('onSheetSelectionModeChanged') sheetSelectionMode: boolean = false;
  @StorageProp('wm_lxUpdating') lxUpdating: boolean = false;
  @StorageProp('topSafeVp') topSafeVp: number = 36;
  @StorageProp('bottomSafeVp') bottomSafeVp: number = 24;
  @StorageProp('isDarkMode') isDarkMode: boolean = false;
  @StorageProp('wm_materialLevel') materialLevel: AppMaterialLevel = WhaleTheme.DEFAULT_MATERIAL_LEVEL;
  @StorageProp('wm_materialRev') materialRev: number = 0;
  @StorageProp('breakpoint') breakpoint: AppBreakpoint = 'sm';
  @StorageLink('wm_mineActivePlatform') mineActivePlatform: string = '';
  @StorageProp('wm_localDownloadsTab') localDownloadsTab: number = 0;
  @Provide('navPathStack') navPathStack: NavPathStack = new NavPathStack();
  private tabSwitchSeq: number = 0;
  private searchCloseTimerId: number = -1;
  private searchFocusTimerId: number = -1;
  private searchAnimSeq: number = 0;
  private sheetSearchCloseTimerId: number = -1;
  private sheetSearchFocusTimerId: number = -1;
  private sheetSearchAnimSeq: number = 0;
  private selectionDockTimerId: number = -1;
  private jumpSearchRestoreTimerId: number = -1;
  private discoverScroller: ListScroller = new ListScroller();
  private libraryScroller: Scroller = new Scroller();
  private splitPlaceholderContent: ComponentContent<Object> | undefined = undefined;
  // 用于在主动清空路由栈跳转搜索时，避免来源播放页的详情页销毁钩子误拉起播放页
  private suppressPlayerRestoreOnClear: boolean = false;

  aboutToAppear(): void {
    WhaleStore.get().initialize();
    this.splitPlaceholderContent = new ComponentContent(this.getUIContext(), wrapBuilder(buildSplitPlaceholder));
    AppStorage.setOrCreate<number>('wm_playerDragP', -1);
    if (this.mineActivePlatform === 'kg') {
      this.mineActivePlatform = '';
    }
    this.navPathStack.setInterception({
      willShow: (
        from: NavDestinationContext | NavBar,
        _to: NavDestinationContext | NavBar,
        operation: NavigationOperation,
        _isAnimated: boolean
      ) => {
        // 在详情页执行弹出转场前即刻还原全屏播放页及操作抽屉，彻底避免先露底层「我的」页再重新拉起播放页
        if (operation === NavigationOperation.POP && from !== 'navBar' && !this.suppressPlayerRestoreOnClear) {
          if (from.pathInfo.name === 'SheetDetail') {
            const navParam = from.pathInfo.param as SheetNavParam | undefined;
            if (navParam !== undefined && navParam.fromNowPlaying === true) {
              AppStorage.setOrCreate<boolean>('wm_playerDirectRestore', true);
              AppStorage.setOrCreate<boolean>('wm_playerRestoreActionDrawer', navParam.fromActionDrawer === true);
              this.bgOpenP = 1;
              this.showNowPlaying = true;
            }
          }
        }
      },
      didShow: () => {
        this.syncActiveNavRoute();
      }
    });
  }

  aboutToDisappear(): void {
    if (this.searchCloseTimerId !== -1) {
      clearTimeout(this.searchCloseTimerId);
      this.searchCloseTimerId = -1;
    }
    if (this.searchFocusTimerId !== -1) {
      clearTimeout(this.searchFocusTimerId);
      this.searchFocusTimerId = -1;
    }
    if (this.sheetSearchCloseTimerId !== -1) {
      clearTimeout(this.sheetSearchCloseTimerId);
      this.sheetSearchCloseTimerId = -1;
    }
    if (this.sheetSearchFocusTimerId !== -1) {
      clearTimeout(this.sheetSearchFocusTimerId);
      this.sheetSearchFocusTimerId = -1;
    }
    if (this.selectionDockTimerId !== -1) {
      clearTimeout(this.selectionDockTimerId);
      this.selectionDockTimerId = -1;
    }
    if (this.jumpSearchRestoreTimerId !== -1) {
      clearTimeout(this.jumpSearchRestoreTimerId);
      this.jumpSearchRestoreTimerId = -1;
    }
  }

  private dockRevealForOpenP(openVal: number): number {
    // 跟手下拉时底层播控台柔和显现至 0.85，松手入槽期间补满至 1.0 形成连贯交接
    return Math.max(0, Math.min(0.85, (0.72 - openVal) / 0.62));
  }

  onPlayerDragPChanged(): void {
    if (this.playerDragP >= 0) {
      // 拖拽过程中实时同步 bgOpenP 与真实播控台渐显进度，避免松手回跳闪烁
      const clamped = Math.max(0, Math.min(1, this.playerDragP));
      this.bgOpenP = clamped;
      this.dockRevealP = this.dockRevealForOpenP(clamped);
    } else if (this.showNowPlaying && this.bgOpenP < 0.999) {
      // 下拉未达收起阈值松手回弹时，背景页平滑缩回 0.945、播控台同步隐去
      this.getUIContext().animateTo({ curve: curves.springMotion(0.46, 1.0) }, () => {
        this.bgOpenP = 1;
      });
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.dockRevealP = 0;
      });
    }
  }

  onShowNowPlayingChanged(): void {
    if (this.playerDragP >= 0) {
      const clamped = Math.max(0, Math.min(1, this.playerDragP));
      this.bgOpenP = clamped;
      this.dockRevealP = this.dockRevealForOpenP(clamped);
    }
    AppStorage.setOrCreate<number>('wm_playerDragP', -1);
    if (this.showNowPlaying) {
      // 从歌手/专辑详情直返播放页时，背景状态直接锁定为 1，不触发自底向上放大动画
      if (AppStorage.get<boolean>('wm_playerDirectRestore') === true || this.bgOpenP >= 0.999) {
        this.bgOpenP = 1;
        this.dockRevealP = 0;
        return;
      }
      this.getUIContext().animateTo({ curve: curves.springMotion(0.46, 1.0) }, () => {
        this.bgOpenP = 1;
      });
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.dockRevealP = 0;
      });
    } else {
      // 从播放页直跳歌手/专辑详情时，直接复位 bgOpenP 避免与详情页推入转场叠影
      if (AppStorage.get<boolean>('wm_playerInstantHide') === true) {
        this.bgOpenP = 0;
        this.dockRevealP = 1;
        return;
      }
      const o = Math.max(0.08, Math.min(1, this.bgOpenP));
      const revealDur = Math.max(240, Math.round(340 * Math.pow(o, 0.40)));
      this.getUIContext().animateTo({ curve: curves.springMotion(0.48, 1.02) }, () => {
        this.bgOpenP = 0;
      });
      // 与上层卡片 260–380ms 的舒缓落位溶解同频，总时长对齐展开动画
      this.getUIContext().animateTo({
        duration: revealDur,
        curve: curves.cubicBezierCurve(0.32, 0.0, 0.30, 1.0)
      }, () => {
        this.dockRevealP = 1;
      });
    }
  }

  private effectiveOpenP(): number {
    return Math.max(0, Math.min(1, this.bgOpenP));
  }

  /** 进入二级路由（如从搜索点进歌单/专辑详情）时让底层 HdsNavigation 恢复正常显隐与比例。 */
  private effectiveSearchP(): number {
    if (this.activeNavRoute.length > 0) {
      return 0;
    }
    return Math.max(0, Math.min(1, this.searchOpenP));
  }

  /**
   * 计算顶栏右上角搜索圆形按钮（40×40vp）的精确位置：
   * 窗口启用了 setWindowLayoutFullScreen(true)，根层 Stack 起点位于屏幕顶边 y = 0（含状态栏），
   * 因此 56vp HdsTitleBar 内 40vp 按钮垂直居中于 y = topSafeVp + 7.5vp，
   * 以按钮实际几何为基准使全部场景搜索栏与原按钮完全齐平、绝不侵入状态栏。
   */
  private searchBtnOriginX(originTab: number): number {
    const margin = WhaleTheme.pageMargin(this.breakpoint);
    const rightInset = originTab === 0 ? 40 : 88;
    return Math.max(margin, this.hostW - margin - rightInset);
  }

  private searchBarTopY(): number {
    return Math.max(0, this.topSafeVp) + 7.5;
  }

  private searchBarFullW(): number {
    const margin = WhaleTheme.pageMargin(this.breakpoint);
    return Math.max(220, this.hostW - margin * 2);
  }

  private searchMorphX(originTab: number, p: number): number {
    const originX = this.searchBtnOriginX(originTab);
    const targetX = WhaleTheme.pageMargin(this.breakpoint);
    return originX + (targetX - originX) * p;
  }

  private searchMorphW(p: number): number {
    return 40 + (this.searchBarFullW() - 40) * p;
  }

  onBackPress(): boolean {
    if (this.showNowPlaying) {
      // 交由 NowPlayingSheet 优先逐级退回二级抽屉/收起抽屉，无抽屉时再收起全屏播放页
      const tick = AppStorage.get<number>('wm_playerBackPressTick') ?? 0;
      AppStorage.setOrCreate<number>('wm_playerBackPressTick', tick + 1);
      return true;
    }
    if (this.sheetSelectionMode) {
      const tick = AppStorage.get<number>('wm_exitSelectionTick') ?? 0;
      AppStorage.setOrCreate<number>('wm_exitSelectionTick', tick + 1);
      return true;
    }
    if (this.isSheetSearchOpen) {
      this.closeSheetSearch();
      return true;
    }
    // 从统一搜索层按系统返回键时平滑收缩回来源页按钮，而非直接退出应用
    if (this.activeNavRoute.length === 0 && this.isGlobalSearchOpen) {
      this.closeGlobalSearch();
      return true;
    }
    return false;
  }

  private syncActiveNavRoute(): void {
    const names = this.navPathStack.getAllPathName();
    const topName = names.length > 0 ? names[names.length - 1] : '';
    if (topName !== this.activeNavRoute) {
      if (topName !== 'SheetDetail' && topName !== 'LibraryCategory') {
        this.resetSheetSearchImmediately();
      }
      this.getUIContext().animateTo({ curve: WhaleTheme.SPRING_TRANSITION }, () => {
        this.activeNavRoute = topName;
      });
    }
  }

  /**
   * 歌单多选三阶段衔接动画（第二阶段）：
   * - 进入多选时先等待 90ms 让歌曲列表完成集体右移起手，再让底部 Dock 向下缩小并淡出消失；
   * - 退出多选时在多选底栏开始收起后（90ms）平滑放大上浮还原。
   */
  onSheetSelectionModeChanged(): void {
    if (this.selectionDockTimerId >= 0) {
      clearTimeout(this.selectionDockTimerId);
      this.selectionDockTimerId = -1;
    }
    const entering = this.sheetSelectionMode;
    this.selectionDockTimerId = setTimeout(() => {
      this.selectionDockTimerId = -1;
      if (entering) {
        this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
          this.selectionDockP = 1;
        });
      } else {
        this.getUIContext().animateTo({ curve: curves.springMotion(0.38, 0.94) }, () => {
          this.selectionDockP = 0;
        });
      }
    }, 90);
  }

  private shouldShowFloatingDock(): boolean {
    // 多选态保持挂载以承载「向下缩小收起消失」动画，仅设置页不渲染 Dock
    if (
      this.activeNavRoute === 'Settings'
      || this.activeNavRoute === 'SettingsSection'
      || this.activeNavRoute === 'AppearanceComponent'
    ) {
      return false;
    }
    return true;
  }

  private switchRootTab(idx: number): void {
    if (this.currentTabIndex === idx) {
      return;
    }
    const seq = ++this.tabSwitchSeq;
    this.isTabSwitching = true;
    this.currentTabIndex = idx;
    // 单一连续弹簧轨道驱动双页同轨肩并肩滑移，消除旧 Tabs 切页时的瞬隐白屏与不可打断感
    this.getUIContext().animateTo({
      curve: curves.springMotion(0.42, 1.0),
      onFinish: () => {
        if (this.tabSwitchSeq === seq) {
          this.isTabSwitching = false;
        }
      }
    }, () => {
      if (this.tabSwitchSeq === seq) {
        this.tabStageP = idx;
      }
    });
    if (this.isGlobalSearchOpen) {
      this.closeGlobalSearch();
    }
  }

  /**
   * 统一全屏搜索展开：不切换底层 Tab，直接从当前页搜索按钮形变为完整搜索框，
   * 同时令底层当前页面平滑下沉并淡出，保证「首页」与「我的」两页动效完全一致。
   */
  private openGlobalSearchFromTab(fromTab: number): void {
    this.searchAnimSeq++;
    if (this.searchCloseTimerId >= 0) {
      clearTimeout(this.searchCloseTimerId);
      this.searchCloseTimerId = -1;
    }
    if (this.searchFocusTimerId >= 0) {
      clearTimeout(this.searchFocusTimerId);
      this.searchFocusTimerId = -1;
    }
    this.searchOriginTab = fromTab;
    this.isGlobalSearchOpen = true;
    this.searchPillOpacity = 1;
    if (!this.searchMounted) {
      // 首帧以 searchOpenP = 0 挂载，在浮层 onAppear 后启动弹簧形变，确保 0 -> 1 完整插值
      this.searchOpenP = 0;
      this.searchMounted = true;
    } else {
      this.getUIContext().animateTo({ curve: curves.springMotion(0.36, 1) }, () => {
        this.searchOpenP = 1;
      });
    }
    this.searchFocusTimerId = setTimeout(() => {
      this.searchFocusTimerId = -1;
      if (this.isGlobalSearchOpen && this.activeNavRoute.length === 0) {
        try {
          this.getUIContext().getFocusController().requestFocus('wm_global_search_input');
        } catch (_err) {
          // 忽略偶发焦点未就绪异常，用户仍可直接轻触输入
        }
      }
    }, 140);
  }

  private closeGlobalSearch(): void {
    const seq = ++this.searchAnimSeq;
    if (this.searchFocusTimerId >= 0) {
      clearTimeout(this.searchFocusTimerId);
      this.searchFocusTimerId = -1;
    }
    if (this.searchCloseTimerId >= 0) {
      clearTimeout(this.searchCloseTimerId);
      this.searchCloseTimerId = -1;
    }
    // 起手立即释放输入框焦点，避免在动画末段卸载 TextInput 时叠加键盘收起掉帧
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (_err) {
      // 忽略焦点未持有时的异常
    }
    this.isGlobalSearchOpen = false;
    // 使用舒缓无拖尾的减速曲线收拢到原生 40×40 搜索图标位置，兼顾从容节奏与末端零顿挫
    this.getUIContext().animateTo({
      duration: 420,
      curve: curves.cubicBezierCurve(0.20, 0.92, 0.30, 1.0)
    }, () => {
      this.searchOpenP = 0;
    });
    // 末段贴合到 40×40 圆形按钮后进行 120ms 交叉淡出，无缝交接给底层原生 HdsTitleBar 搜索图标后再静默卸载
    this.searchCloseTimerId = setTimeout(() => {
      this.searchCloseTimerId = -1;
      if (this.searchAnimSeq !== seq || this.isGlobalSearchOpen) {
        return;
      }
      this.getUIContext().animateTo({
        duration: 120,
        curve: Curve.EaseOut,
        onFinish: () => {
          if (this.searchAnimSeq === seq && !this.isGlobalSearchOpen) {
            this.searchMounted = false;
            this.searchPillOpacity = 1;
            this.searchQuery = '';
          }
        }
      }, () => {
        this.searchPillOpacity = 0;
      });
    }, 315);
  }

  /**
   * 歌单内顶部悬浮搜索：直接从歌单/收藏顶栏右上角搜索圆形按钮形变为完整悬浮搜索胶囊，
   * 全过程保持悬浮于歌单顶部，下方曲目列表可随时滚动浏览。
   */
  private openSheetSearch(): void {
    this.sheetSearchAnimSeq++;
    if (this.sheetSearchCloseTimerId >= 0) {
      clearTimeout(this.sheetSearchCloseTimerId);
      this.sheetSearchCloseTimerId = -1;
    }
    if (this.sheetSearchFocusTimerId >= 0) {
      clearTimeout(this.sheetSearchFocusTimerId);
      this.sheetSearchFocusTimerId = -1;
    }
    this.isSheetSearchOpen = true;
    this.sheetSearchPillOpacity = 1;
    AppStorage.setOrCreate<boolean>('wm_sheetSearchOpen', true);
    if (!this.sheetSearchMounted) {
      this.sheetSearchOpenP = 0;
      this.sheetSearchMounted = true;
    } else {
      this.getUIContext().animateTo({ curve: curves.springMotion(0.36, 1) }, () => {
        this.sheetSearchOpenP = 1;
      });
    }
    this.sheetSearchFocusTimerId = setTimeout(() => {
      this.sheetSearchFocusTimerId = -1;
      if (this.isSheetSearchOpen) {
        try {
          this.getUIContext().getFocusController().requestFocus('wm_sheet_search_input');
        } catch (_err) {
          // 忽略焦点未就绪时的瞬时异常
        }
      }
    }, 140);
  }

  private closeSheetSearch(): void {
    const seq = ++this.sheetSearchAnimSeq;
    if (this.sheetSearchFocusTimerId >= 0) {
      clearTimeout(this.sheetSearchFocusTimerId);
      this.sheetSearchFocusTimerId = -1;
    }
    if (this.sheetSearchCloseTimerId >= 0) {
      clearTimeout(this.sheetSearchCloseTimerId);
      this.sheetSearchCloseTimerId = -1;
    }
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (_err) {
      // 忽略焦点未持有时的异常
    }
    this.isSheetSearchOpen = false;
    AppStorage.setOrCreate<boolean>('wm_sheetSearchOpen', false);
    this.sheetSearchQuery = '';
    AppStorage.setOrCreate<string>('wm_sheetFilterQuery', '');
    this.getUIContext().animateTo({
      duration: 420,
      curve: curves.cubicBezierCurve(0.20, 0.92, 0.30, 1.0)
    }, () => {
      this.sheetSearchOpenP = 0;
    });
    this.sheetSearchCloseTimerId = setTimeout(() => {
      this.sheetSearchCloseTimerId = -1;
      if (this.sheetSearchAnimSeq !== seq || this.isSheetSearchOpen) {
        return;
      }
      this.getUIContext().animateTo({
        duration: 120,
        curve: Curve.EaseOut,
        onFinish: () => {
          if (this.sheetSearchAnimSeq === seq && !this.isSheetSearchOpen) {
            this.sheetSearchMounted = false;
            this.sheetSearchPillOpacity = 1;
          }
        }
      }, () => {
        this.sheetSearchPillOpacity = 0;
      });
    }, 315);
  }

  private resetSheetSearchImmediately(): void {
    this.sheetSearchAnimSeq++;
    if (this.sheetSearchCloseTimerId >= 0) {
      clearTimeout(this.sheetSearchCloseTimerId);
      this.sheetSearchCloseTimerId = -1;
    }
    if (this.sheetSearchFocusTimerId >= 0) {
      clearTimeout(this.sheetSearchFocusTimerId);
      this.sheetSearchFocusTimerId = -1;
    }
    this.isSheetSearchOpen = false;
    this.sheetSearchMounted = false;
    this.sheetSearchOpenP = 0;
    this.sheetSearchPillOpacity = 1;
    this.sheetSearchQuery = '';
    AppStorage.setOrCreate<boolean>('wm_sheetSearchOpen', false);
    AppStorage.setOrCreate<string>('wm_sheetFilterQuery', '');
  }

  private statusBarStyle(): SystemBarStyle {
    return {
      statusBarContentColor: this.isDarkMode ? '#E5FFFFFF' : '#E5000000'
    };
  }

  /**
   * 构建一级首页/我的页的沉浸渐变模糊标题栏配置。
   * 顶部渐隐模糊较标题栏底边多延展 32vp，背景与页底一致以自然融合滚动内容；
   * 显式绑定 `WhaleTheme.TEXT_PRIMARY` 防止浅色背板上系统默认反白导致白底白字不可读。
   */
  private rootTitleBarOptions(): HdsNavigationTitleBarOptions {
    const menus: Array<HdsNavigationMenuItemOptions> = this.currentTabIndex === 0
      ? [
          {
            content: {
              icon: $r('sys.symbol.magnifyingglass'),
              label: '搜索',
              action: () => {
                this.openGlobalSearchFromTab(0);
              }
            }
          }
        ]
      : [
          {
            content: {
              icon: $r('sys.symbol.magnifyingglass'),
              label: '搜索',
              action: () => {
                this.openGlobalSearchFromTab(1);
              }
            }
          },
          {
            content: {
              icon: $r('sys.symbol.gearshape'),
              label: '设置',
              action: () => {
                const param: SettingsNavParam = { initialTab: 0 };
                this.navPathStack.pushPath({ name: 'Settings', param: param });
              }
            }
          }
        ];

    return {
      avoidLayoutSafeArea: true,
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR
        },
        originalStyle: {
          backgroundStyle: {
            backgroundColor: Color.Transparent,
            maskExtraHeight: WhaleTheme.TITLEBAR_BLUR_EXTENSION
          },
          contentStyle: {
            titleStyle: {
              mainTitleColor: WhaleTheme.TEXT_PRIMARY,
              subTitleColor: WhaleTheme.TEXT_SECONDARY
            },
            menuStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            },
            backIconStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            }
          }
        },
        scrollEffectStyle: {
          backgroundStyle: {
            backgroundColor: WhaleTheme.PAGE_BG,
            maskExtraHeight: WhaleTheme.TITLEBAR_BLUR_EXTENSION
          },
          contentStyle: {
            titleStyle: {
              mainTitleColor: WhaleTheme.TEXT_PRIMARY,
              subTitleColor: WhaleTheme.TEXT_SECONDARY
            },
            menuStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            },
            backIconStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            }
          }
        },
        systemMaterialEffect: {
          materialType: WhaleTheme.resolveHdsMaterialEffect(this.materialLevel).materialType,
          materialLevel: WhaleTheme.resolveHdsMaterialEffect(this.materialLevel).materialLevel
        }
      },
      content: {
        title: {
          mainTitle: this.currentTabIndex === 0 ? $r('app.string.tab_home') : $r('app.string.tab_mine')
        },
        menu: {
          value: menus
        }
      }
    };
  }

  /**
   * 统一构造二级 HdsNavDestination 沉浸标题栏，自动承接光感圆形返回按钮与滚动渐变模糊。
   */
  private subPageTitleBar(
    title: string,
    menuItems?: Array<HdsNavigationMenuItemOptions>
  ): HdsNavigationTitleBarOptions {
    return {
      avoidLayoutSafeArea: true,
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR
        },
        originalStyle: {
          backgroundStyle: {
            backgroundColor: Color.Transparent,
            maskExtraHeight: WhaleTheme.TITLEBAR_BLUR_EXTENSION
          },
          contentStyle: {
            titleStyle: {
              mainTitleColor: WhaleTheme.TEXT_PRIMARY,
              subTitleColor: WhaleTheme.TEXT_SECONDARY
            },
            menuStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            },
            backIconStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            }
          }
        },
        scrollEffectStyle: {
          backgroundStyle: {
            backgroundColor: WhaleTheme.PAGE_BG,
            maskExtraHeight: WhaleTheme.TITLEBAR_BLUR_EXTENSION
          },
          contentStyle: {
            titleStyle: {
              mainTitleColor: WhaleTheme.TEXT_PRIMARY,
              subTitleColor: WhaleTheme.TEXT_SECONDARY
            },
            menuStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            },
            backIconStyle: {
              iconColor: WhaleTheme.TEXT_PRIMARY
            }
          }
        },
        systemMaterialEffect: {
          materialType: WhaleTheme.resolveHdsMaterialEffect(this.materialLevel).materialType,
          materialLevel: WhaleTheme.resolveHdsMaterialEffect(this.materialLevel).materialLevel
        }
      },
      content: {
        title: {
          mainTitle: title
        },
        menu: menuItems !== undefined && menuItems.length > 0
          ? { value: menuItems }
          : undefined
      }
    };
  }

  private handleDestinationBackPress(): boolean {
    if (this.showNowPlaying) {
      const tick = AppStorage.get<number>('wm_playerBackPressTick') ?? 0;
      AppStorage.setOrCreate<number>('wm_playerBackPressTick', tick + 1);
      return true;
    }
    if (this.sheetSelectionMode) {
      const tick = AppStorage.get<number>('wm_exitSelectionTick') ?? 0;
      AppStorage.setOrCreate<number>('wm_exitSelectionTick', tick + 1);
      return true;
    }
    if (this.isSheetSearchOpen) {
      this.closeSheetSearch();
      return true;
    }
    return false;
  }

  onJumpHomeSearch(): void {
    if (this.jumpHomeSearchTick <= 0) {
      return;
    }
    this.suppressPlayerRestoreOnClear = true;
    this.navPathStack.clear();
    this.activeNavRoute = '';
    if (this.jumpSearchRestoreTimerId !== -1) {
      clearTimeout(this.jumpSearchRestoreTimerId);
    }
    this.jumpSearchRestoreTimerId = setTimeout(() => {
      this.jumpSearchRestoreTimerId = -1;
      this.suppressPlayerRestoreOnClear = false;
    }, 300);
    this.openGlobalSearchFromTab(this.currentTabIndex);
  }

  private lxUpdateMenus(): Array<HdsNavigationMenuItemOptions> {
    return [
      {
        content: {
          icon: $r('sys.symbol.arrow_clockwise'),
          label: this.lxUpdating ? '更新中' : '更新',
          action: () => {
            if (!this.lxUpdating) {
              const cur = AppStorage.get<number>('wm_lxUpdateTick') ?? 0;
              AppStorage.setOrCreate<number>('wm_lxUpdateTick', cur + 1);
            }
          }
        }
      }
    ];
  }

  private sheetSearchMenus(): Array<HdsNavigationMenuItemOptions> {
    return [
      {
        content: {
          icon: $r('sys.symbol.magnifyingglass'),
          label: '歌单内搜索',
          action: () => {
            this.openSheetSearch();
          }
        }
      }
    ];
  }

  private localDownloadsMenus(): Array<HdsNavigationMenuItemOptions> {
    if (this.localDownloadsTab !== 0) {
      return [];
    }
    return [
      {
        content: {
          icon: $r('sys.symbol.plus'),
          label: '导入本地音频',
          action: () => {
            const cur = AppStorage.get<number>('wm_localImportTrigger') ?? 0;
            AppStorage.setOrCreate<number>('wm_localImportTrigger', cur + 1);
          }
        }
      }
    ];
  }

  @Builder
  NavDestinationBuilder(name: string, param: Object) {
    if (name === 'SheetDetail') {
      HdsNavDestination() {
        SheetDetailView({ param: param as SheetNavParam })
      }
      .titleMode(HdsNavDestinationTitleMode.MINI)
      .titleBar(this.subPageTitleBar((param as SheetNavParam).title, this.sheetSearchMenus()))
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .backgroundColor(WhaleTheme.PAGE_BG)
      .onShown(() => {
        this.syncActiveNavRoute();
      })
      .onHidden(() => {
        this.syncActiveNavRoute();
      })
      .onWillDisappear(() => {
        // 兜底保护：若非标准 pop 路径销毁详情页且 willShow 未提前触发，则仍以直返模式恢复播放页
        const navParam = param as SheetNavParam;
        if (navParam.fromNowPlaying === true && !this.suppressPlayerRestoreOnClear && !this.showNowPlaying) {
          AppStorage.setOrCreate<boolean>('wm_playerDirectRestore', true);
          AppStorage.setOrCreate<boolean>('wm_playerRestoreActionDrawer', navParam.fromActionDrawer === true);
          this.bgOpenP = 1;
          this.showNowPlaying = true;
        }
      })
      .onBackPressed((): boolean => this.handleDestinationBackPress())
    } else if (name === 'LibraryCategory') {
      HdsNavDestination() {
        LibraryCategoryView({ param: param as LibraryCategoryParam })
      }
      .titleMode(HdsNavDestinationTitleMode.MINI)
      .titleBar(
        this.subPageTitleBar(
          (param as LibraryCategoryParam).title,
          (param as LibraryCategoryParam).category === 'favorites' ? this.sheetSearchMenus() : undefined
        )
      )
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .backgroundColor(WhaleTheme.PAGE_BG)
      .onShown(() => {
        this.syncActiveNavRoute();
      })
      .onHidden(() => {
        this.syncActiveNavRoute();
      })
      .onBackPressed((): boolean => this.handleDestinationBackPress())
    } else if (name === 'LocalDownloads' || name === 'Downloads') {
      HdsNavDestination() {
        LocalDownloadsView({
          initialTab: name === 'Downloads'
            ? 1
            : (param !== undefined ? ((param as LocalDownloadsParam).initialTab ?? 0) : 0),
          dedicated: name === 'Downloads'
            ? true
            : (param !== undefined ? ((param as LocalDownloadsParam).dedicated ?? false) : false)
        })
      }
      .titleMode(HdsNavDestinationTitleMode.MINI)
      .titleBar(
        this.subPageTitleBar(
          name === 'Downloads'
            ? '下载'
            : (param !== undefined && (param as LocalDownloadsParam).title !== undefined
              ? (param as LocalDownloadsParam).title!
              : ((param !== undefined && (param as LocalDownloadsParam).initialTab === 1) ? '下载' : '本地')),
          this.localDownloadsMenus()
        )
      )
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .backgroundColor(WhaleTheme.PAGE_BG)
      .onShown(() => {
        this.syncActiveNavRoute();
      })
      .onHidden(() => {
        this.syncActiveNavRoute();
      })
      .onBackPressed((): boolean => this.handleDestinationBackPress())
    } else if (name === 'Settings') {
      HdsNavDestination() {
        SettingsView()
      }
      .titleMode(HdsNavDestinationTitleMode.MINI)
      .titleBar(this.subPageTitleBar('设置'))
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .backgroundColor(WhaleTheme.PAGE_BG)
      .onShown(() => {
        this.syncActiveNavRoute();
      })
      .onHidden(() => {
        this.syncActiveNavRoute();
      })
      .onBackPressed((): boolean => this.handleDestinationBackPress())
    } else if (name === 'SettingsSection') {
      HdsNavDestination() {
        SettingsSectionView({ param: param as SettingsSectionParam })
      }
      .titleMode(HdsNavDestinationTitleMode.MINI)
      .titleBar(
        this.subPageTitleBar(
          (param as SettingsSectionParam).title,
          (param as SettingsSectionParam).section === 'lx_sources' ? this.lxUpdateMenus() : undefined
        )
      )
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .backgroundColor(WhaleTheme.PAGE_BG)
      .onShown(() => {
        this.syncActiveNavRoute();
      })
      .onHidden(() => {
        this.syncActiveNavRoute();
      })
      .onBackPressed((): boolean => this.handleDestinationBackPress())
    } else if (name === 'AppearanceComponent') {
      HdsNavDestination() {
        ComponentMaterialDetailView({ param: param as AppearanceComponentParam })
      }
      .titleMode(HdsNavDestinationTitleMode.MINI)
      .titleBar(this.subPageTitleBar((param as AppearanceComponentParam).title))
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .backgroundColor(WhaleTheme.PAGE_BG)
      .onShown(() => {
        this.syncActiveNavRoute();
      })
      .onHidden(() => {
        this.syncActiveNavRoute();
      })
      .onBackPressed((): boolean => this.handleDestinationBackPress())
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      HdsNavigation(this.navPathStack) {
        // 常驻双页同轨连续滑动舞台：首页与「我的」始终保持挂载与滚动位置，切换时肩并肩滑过配轻景深微缩放，零白屏闪烁
        Stack({ alignContent: Alignment.TopStart }) {
          Column() {
            DiscoverView({ scroller: this.discoverScroller })
          }
          .width('100%')
          .height('100%')
          .translate({ x: -Math.max(0, Math.min(1, this.tabStageP)) * Math.max(320, this.hostW) })
          .scale({
            x: 1 - 0.03 * Math.max(0, Math.min(1, this.tabStageP)),
            y: 1 - 0.03 * Math.max(0, Math.min(1, this.tabStageP))
          })
          .opacity(1 - 0.18 * Math.max(0, Math.min(1, this.tabStageP)))
          .visibility(this.isTabSwitching || this.currentTabIndex === 0 ? Visibility.Visible : Visibility.Hidden)
          .hitTestBehavior(this.currentTabIndex === 0 ? HitTestMode.Default : HitTestMode.None)

          Column() {
            LibraryView({ scroller: this.libraryScroller })
          }
          .width('100%')
          .height('100%')
          .translate({ x: (1 - Math.max(0, Math.min(1, this.tabStageP))) * Math.max(320, this.hostW) })
          .scale({
            x: 1 - 0.03 * (1 - Math.max(0, Math.min(1, this.tabStageP))),
            y: 1 - 0.03 * (1 - Math.max(0, Math.min(1, this.tabStageP)))
          })
          .opacity(1 - 0.18 * (1 - Math.max(0, Math.min(1, this.tabStageP))))
          .visibility(this.isTabSwitching || this.currentTabIndex === 1 ? Visibility.Visible : Visibility.Hidden)
          .hitTestBehavior(this.currentTabIndex === 1 ? HitTestMode.Default : HitTestMode.None)
        }
        .width('100%')
        .height('100%')
        .clip(true)
      }
      .titleMode(HdsNavigationTitleMode.MINI)
      .titleBar(this.rootTitleBarOptions())
      .systemBarStyle(this.statusBarStyle(), this.statusBarStyle())
      .hideBackButton(true)
      .navDestination(this.NavDestinationBuilder)
      .mode(NavigationMode.Auto)
      .navBarWidthRange({ minWidth: 320, maxWidth: 420 })
      .minContentWidth(360)
      .splitPlaceholder(this.splitPlaceholderContent!)
      .bindToScrollable([this.discoverScroller, this.libraryScroller])
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .width('100%')
      .height('100%')
      .backgroundColor(WhaleTheme.PAGE_BG)
      .scale({
        x: 1 - 0.055 * this.effectiveOpenP() - 0.03 * this.effectiveSearchP(),
        y: 1 - 0.055 * this.effectiveOpenP() - 0.03 * this.effectiveSearchP()
      })
      .translate({ y: 26 * this.effectiveSearchP() })
      .opacity(Math.max(0, 1 - this.effectiveSearchP() * 1.28))
      .accessibilityLevel(
        (this.showNowPlaying || (this.activeNavRoute.length === 0 && (this.isGlobalSearchOpen || this.searchOpenP > 0.05)))
          ? 'no-hide-descendants'
          : 'auto'
      )
      .hitTestBehavior(
        (this.activeNavRoute.length === 0 && (this.isGlobalSearchOpen || this.searchOpenP > 0.05))
          ? HitTestMode.None
          : HitTestMode.Default
      )

      // 统一全屏搜索浮层（位于 HdsNavigation 之上、Dock 与播放页之下；从当前页搜索按钮单一连续胶囊形变展开）
      if (this.searchMounted) {
        Stack({ alignContent: Alignment.TopStart }) {
          // 柔和背景幕布，承接底层页面下沉淡出
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(WhaleTheme.PAGE_BG)
            .opacity(Math.min(1, this.searchOpenP * 1.15))

          // 搜索历史与聚合结果内容区（随搜索框展开平滑上浮淡入）
          Column() {
            SearchView({
              embedded: true,
              externalQuery: this.searchQuery,
              submitTick: this.searchSubmitTick,
              onSelectHistory: (kw: string) => {
                this.searchQuery = kw;
              }
            })
          }
          .width('100%')
          .height('100%')
          .padding({ top: this.searchBarTopY() + 48 })
          .opacity(Math.max(0, Math.min(1, (this.searchOpenP - 0.22) / 0.62)))
          .translate({ y: (1 - this.searchOpenP) * 24 })

          // 单一连续形变搜索胶囊：内层使用定宽 Stack 承接输入区与取消按钮，避免宽度缩至 40vp 时触发布局重排卡顿
          Stack({ alignContent: Alignment.Center }) {
            Stack({ alignContent: Alignment.Start }) {
              Row() {
                SymbolGlyph($r('sys.symbol.magnifyingglass'))
                  .fontSize(24)
                  .fontColor([WhaleTheme.TEXT_PRIMARY])
              }
              .width(40)
              .height(40)
              .justifyContent(FlexAlign.Center)

              Row({ space: 6 }) {
                TextInput({ text: this.searchQuery, placeholder: $r('app.string.search_placeholder') })
                  .layoutWeight(1)
                  .height(40)
                  .padding({ left: 0, right: 4 })
                  .backgroundColor(Color.Transparent)
                  .fontSize(WhaleTheme.BODY_M)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                  .placeholderColor(WhaleTheme.TEXT_MUTED)
                  .caretColor(WhaleTheme.ACCENT_PRIMARY)
                  .enterKeyType(EnterKeyType.Search)
                  .id('wm_global_search_input')
                  .onChange((val: string) => {
                    this.searchQuery = val;
                  })
                  .onSubmit(() => {
                    this.searchSubmitTick++;
                  })

                if (this.searchQuery.length > 0) {
                  Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                    SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
                      .fontSize(16)
                      .fontColor([WhaleTheme.TEXT_MUTED])
                  }
                  .width(28)
                  .height(28)
                  .responseRegion({ x: -6, y: -6, width: 40, height: 40 })
                  .accessibilityText('清空关键词')
                  .onClick(() => {
                    this.searchQuery = '';
                  })
                }

                Divider()
                  .vertical(true)
                  .height(16)
                  .color(WhaleTheme.DIVIDER)
                  .strokeWidth(0.7)

                Button($r('app.string.action_cancel'), { type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .height(36)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: 40 })
                  .padding({ left: 8, right: 12 })
                  .fontSize(WhaleTheme.BODY_M)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.ACCENT_PRIMARY)
                  .borderRadius(18)
                  .onClick(() => {
                    this.closeGlobalSearch();
                  })
              }
              .width(Math.max(120, this.searchBarFullW() - 40))
              .height(40)
              .position({ x: 40, y: 0 })
              .opacity(Math.max(0, Math.min(1, (this.searchOpenP - 0.18) / 0.48)))
            }
            .width('100%')
            .height('100%')
            .borderRadius(20)
            .backgroundColor(Color.Transparent)
            .backgroundEffect(
              this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
            )
            .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
            .clip(true)
          }
          .width(this.searchMorphW(this.searchOpenP))
          .height(40)
          .borderRadius(20)
          .opacity(this.searchPillOpacity)
          .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)
          .position({ x: this.searchMorphX(this.searchOriginTab, this.searchOpenP), y: this.searchBarTopY() })
        }
        .width('100%')
        .height('100%')
        .onAppear(() => {
          if (this.isGlobalSearchOpen && this.searchOpenP < 1) {
            this.getUIContext().animateTo({ curve: curves.springMotion(0.36, 1) }, () => {
              this.searchOpenP = 1;
            });
          }
        })
        .visibility(this.activeNavRoute.length > 0 ? Visibility.None : Visibility.Visible)
        .hitTestBehavior(
          (this.activeNavRoute.length > 0 || !this.isGlobalSearchOpen)
            ? HitTestMode.None
            : HitTestMode.Default
        )
      }

      // 歌单内顶部悬浮搜索浮层（全过程悬浮在歌单顶部，下方曲目可自由滚动，零拼接单胶囊连贯形变）
      if (this.sheetSearchMounted && (this.activeNavRoute === 'SheetDetail' || this.activeNavRoute === 'LibraryCategory')) {
        Stack({ alignContent: Alignment.TopStart }) {
          // 顶部柔和渐隐遮罩：覆盖状态栏 + 标题栏高度，平滑掩盖下方 HdsNavDestination 的返回图标与标题
          Column()
            .width('100%')
            .height(Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 16)
            .linearGradient({
              direction: GradientDirection.Bottom,
              colors: [
                [WhaleTheme.PAGE_BG, 0.0],
                [WhaleTheme.PAGE_BG, 0.78],
                [WhaleTheme.TABBAR_MASK_START, 1.0]
              ]
            })
            .opacity(this.sheetSearchOpenP)
            .hitTestBehavior(HitTestMode.None)

          // 单一连续悬浮玻璃搜索胶囊：内层定宽 Stack 避免收缩末段触发布局挤压抖动
          Stack({ alignContent: Alignment.Center }) {
            Stack({ alignContent: Alignment.Start }) {
              Row() {
                SymbolGlyph($r('sys.symbol.magnifyingglass'))
                  .fontSize(24)
                  .fontColor([WhaleTheme.TEXT_PRIMARY])
              }
              .width(40)
              .height(40)
              .justifyContent(FlexAlign.Center)

              Row({ space: 6 }) {
                TextInput({ text: this.sheetSearchQuery, placeholder: '在歌单内搜索歌曲、歌手或专辑' })
                  .layoutWeight(1)
                  .height(40)
                  .padding({ left: 0, right: 4 })
                  .backgroundColor(Color.Transparent)
                  .fontSize(WhaleTheme.BODY_M)
                  .fontColor(WhaleTheme.TEXT_PRIMARY)
                  .placeholderColor(WhaleTheme.TEXT_MUTED)
                  .caretColor(WhaleTheme.ACCENT_PRIMARY)
                  .enterKeyType(EnterKeyType.Search)
                  .id('wm_sheet_search_input')
                  .onChange((val: string) => {
                    this.sheetSearchQuery = val;
                    AppStorage.setOrCreate<string>('wm_sheetFilterQuery', val);
                  })

                if (this.sheetSearchQuery.length > 0) {
                  Button({ type: ButtonType.Circle, buttonStyle: ButtonStyleMode.TEXTUAL }) {
                    SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
                      .fontSize(16)
                      .fontColor([WhaleTheme.TEXT_MUTED])
                  }
                  .width(28)
                  .height(28)
                  .responseRegion({ x: -6, y: -6, width: 40, height: 40 })
                  .accessibilityText('清空歌单筛选')
                  .onClick(() => {
                    this.sheetSearchQuery = '';
                    AppStorage.setOrCreate<string>('wm_sheetFilterQuery', '');
                  })
                }

                Divider()
                  .vertical(true)
                  .height(16)
                  .color(WhaleTheme.DIVIDER)
                  .strokeWidth(0.7)

                Button($r('app.string.action_cancel'), { type: ButtonType.Normal, buttonStyle: ButtonStyleMode.TEXTUAL })
                  .height(36)
                  .responseRegion({ x: 0, y: -2, width: '100%', height: 40 })
                  .padding({ left: 8, right: 12 })
                  .fontSize(WhaleTheme.BODY_M)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(WhaleTheme.ACCENT_PRIMARY)
                  .borderRadius(18)
                  .onClick(() => {
                    this.closeSheetSearch();
                  })
              }
              .width(Math.max(120, this.searchBarFullW() - 40))
              .height(40)
              .position({ x: 40, y: 0 })
              .opacity(Math.max(0, Math.min(1, (this.sheetSearchOpenP - 0.18) / 0.48)))
            }
            .width('100%')
            .height('100%')
            .borderRadius(20)
            .backgroundColor(Color.Transparent)
            .backgroundEffect(
              this.materialRev >= 0 ? WhaleTheme.createComponentBackgroundEffect('titlebar', this.isDarkMode) : undefined
            )
            .border(this.materialRev >= 0 ? WhaleTheme.createComponentBorder('titlebar', this.isDarkMode) : undefined)
            .clip(true)
          }
          .width(this.searchMorphW(this.sheetSearchOpenP))
          .height(40)
          .borderRadius(20)
          .opacity(this.sheetSearchPillOpacity)
          .shadow(this.materialRev >= 0 ? WhaleTheme.createComponentShadow('titlebar', this.isDarkMode) : undefined)
          .position({ x: this.searchMorphX(0, this.sheetSearchOpenP), y: this.searchBarTopY() })
        }
        .width('100%')
        .height(Math.max(0, this.topSafeVp) + WhaleTheme.TITLEBAR_HEIGHT + 24)
        .position({ x: 0, y: 0 })
        .hitTestBehavior(HitTestMode.Transparent)
        .onAppear(() => {
          if (this.isSheetSearchOpen && this.sheetSearchOpenP < 1) {
            this.getUIContext().animateTo({ curve: curves.springMotion(0.36, 1) }, () => {
              this.sheetSearchOpenP = 1;
            });
          }
        })
      }

      // 底部渐变柔和蒙层 + 一体式居中 Dock（保持挂载以提供精确坐标，全屏播放页展开或跟手下拉时连续隐现）
      if (this.shouldShowFloatingDock()) {
        Column()
          .width('100%')
          .height(Math.max(WhaleTheme.GAP_MD, this.bottomSafeVp) + WhaleTheme.TABBAR_HEIGHT + WhaleTheme.TABBAR_MASK_EXTENSION)
          .linearGradient({
            direction: GradientDirection.Bottom,
            colors: [
              // 使用同色相 0% 透明起点 + 40% 羽化遮罩，让底层曲目与封面可自然透出于通透 Dock 之下
              [WhaleTheme.TABBAR_MASK_START, 0.0],
              [WhaleTheme.TABBAR_MASK, 0.62],
              [WhaleTheme.TABBAR_MASK, 1.0]
            ]
          })
          .opacity(Math.max(0, 1 - this.effectiveOpenP() * 1.8) * Math.max(0, 1 - this.selectionDockP))
          .hitTestBehavior(HitTestMode.None)

        Column() {
          MiniPlayerBar({
            showNavTabs: this.activeNavRoute.length === 0 && !this.isGlobalSearchOpen,
            activeTabIndex: this.currentTabIndex,
            onSelectTab: (idx: number) => {
              this.switchRootTab(idx);
            }
          })
        }
        .width('100%')
        .padding({
          left: WhaleTheme.pageMargin(this.breakpoint),
          right: WhaleTheme.pageMargin(this.breakpoint)
        })
        .margin({ bottom: Math.max(WhaleTheme.GAP_MD, this.bottomSafeVp) })
        .alignItems(HorizontalAlign.Center)
        // 由独立 dockRevealP 轨道平滑驱动真实播控台显现，与上层卡片前慢后快溶解无缝交叉交接
        .opacity(Math.max(0, Math.min(1, this.dockRevealP)) * Math.max(0, 1 - this.selectionDockP * 1.18))
        .translate({ y: 44 * this.selectionDockP })
        .scale({
          x: Math.max(0.72, 1 + 0.03 * this.effectiveOpenP() - 0.24 * this.selectionDockP),
          y: Math.max(0.72, 1 + 0.03 * this.effectiveOpenP() - 0.24 * this.selectionDockP)
        })
        .hitTestBehavior(
          (this.showNowPlaying || this.effectiveOpenP() > 0.1 || this.sheetSelectionMode || this.selectionDockP > 0.08)
            ? HitTestMode.None
            : HitTestMode.Transparent
        )
      }

      // 常驻预挂载全屏一镜到底播放页（收起时隐身零触控，消除点击 Dock 时的 16ms 挂载延迟与坐标抖动）
      NowPlayingSheet({
        onNavigateToSheet: (param: SheetNavParam) => {
          if (this.isSheetSearchOpen) {
            this.resetSheetSearchImmediately();
          }
          if (this.isGlobalSearchOpen) {
            this.closeGlobalSearch();
          }
          this.navPathStack.pushPath({ name: 'SheetDetail', param: param });
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(WhaleTheme.PAGE_BG)
    .onAreaChange((_oldVal: Area, newVal: Area) => {
      const w = typeof newVal.width === 'number' ? newVal.width : 0;
      const h = typeof newVal.height === 'number' ? newVal.height : 0;
      if (w > 0 && Math.abs(w - this.hostW) > 0.5) {
        this.hostW = w;
      }
      if (h > 0 && Math.abs(h - this.hostH) > 0.5) {
        this.hostH = h;
      }
    })
  }
}
