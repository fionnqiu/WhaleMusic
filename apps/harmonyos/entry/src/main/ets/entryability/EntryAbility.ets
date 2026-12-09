import { AbilityConstant, common, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import {
  AppImmersiveStyle,
  AppMaterialLevel,
  AppThemeMode,
  ComponentMaterialConfig,
  WhaleTheme
} from '../theme/WhaleTheme';
import { SmoothCorner } from '../theme/SmoothCorner';
import { WhaleStore } from '../state/WhaleStore';

const DOMAIN = 0x0026;

export type AppBreakpoint = 'sm' | 'md' | 'lg';

interface SavedThemePayload {
  mode?: string;
  materialLevel?: string;
  immersiveStyle?: string;
  components?: Record<string, ComponentMaterialConfig>;
}

interface ParsedAppearancePrefs {
  mode: AppThemeMode;
  components: Record<string, ComponentMaterialConfig>;
}

/**
 * EntryAbility initializes global context/storage paths, restores persisted appearance mode,
 * tracks HarmonyOS responsive width breakpoints (sm/md/lg), and loads the main ArkUI window stage.
 */
export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | null = null;

  private isValidMaterialLevel(val: Object | undefined): boolean {
    return val === 'adaptive' || val === 'exquisite' || val === 'gentle' || val === 'smooth';
  }

  private isValidImmersiveStyle(val: Object | undefined): boolean {
    return val === 'ultra_thin'
      || val === 'thin'
      || val === 'regular'
      || val === 'thick'
      || val === 'ultra_thick';
  }

  private readSavedAppearancePrefs(): ParsedAppearancePrefs {
    const out: ParsedAppearancePrefs = {
      mode: 'system',
      components: WhaleTheme.defaultComponentMaterials()
    };
    try {
      const path = `${this.context.filesDir}/theme_mode.json`;
      if (!fileIo.accessSync(path)) {
        return out;
      }
      const parsed = JSON.parse(fileIo.readTextSync(path)) as SavedThemePayload;
      if (parsed.mode === 'light' || parsed.mode === 'dark' || parsed.mode === 'system') {
        out.mode = parsed.mode;
      }
      if (parsed.components !== undefined && parsed.components !== null && typeof parsed.components === 'object') {
        for (let i = 0; i < WhaleTheme.MATERIAL_COMPONENT_KEYS.length; i++) {
          const key = WhaleTheme.MATERIAL_COMPONENT_KEYS[i];
          const item = parsed.components[key];
          if (item !== undefined && item !== null) {
            const lvl: AppMaterialLevel = this.isValidMaterialLevel(item.materialLevel)
              ? item.materialLevel
              : WhaleTheme.DEFAULT_MATERIAL_LEVEL;
            const sty: AppImmersiveStyle = this.isValidImmersiveStyle(item.immersiveStyle)
              ? item.immersiveStyle
              : WhaleTheme.DEFAULT_IMMERSIVE_STYLE;
            out.components[key] = { materialLevel: lvl, immersiveStyle: sty };
          }
        }
      }
    } catch (_err) {
      // Ignore unreadable or missing theme preference file.
    }
    return out;
  }

  private toColorMode(mode: AppThemeMode): ConfigurationConstant.ColorMode {
    if (mode === 'light') {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    if (mode === 'dark') {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  }

  private applyStatusBarColor(isDark: boolean): void {
    if (this.mainWindow === null) {
      return;
    }
    // 播放页已跟随系统深浅色背景，状态栏图标直接严格跟随深浅色保持对比度
    this.mainWindow.setWindowSystemBarProperties({
      statusBarContentColor: isDark ? '#E5FFFFFF' : '#E5000000'
    }).catch(() => {});
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const savedPrefs = this.readSavedAppearancePrefs();
    const savedMode = savedPrefs.mode;
    this.context.getApplicationContext().setColorMode(this.toColorMode(savedMode));
    const initialDark = savedMode === 'dark'
      ? true
      : (savedMode === 'light'
        ? false
        : this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);

    AppStorage.setOrCreate('abilityContext', this.context);
    AppStorage.setOrCreate('filesDir', this.context.filesDir);
    AppStorage.setOrCreate<AppBreakpoint>('breakpoint', 'sm');
    AppStorage.setOrCreate<number>('windowWidthVp', 390);
    AppStorage.setOrCreate<number>('windowHeightVp', 844);
    AppStorage.setOrCreate<AppThemeMode>('wm_themeMode', savedMode);
    AppStorage.setOrCreate<Record<string, ComponentMaterialConfig>>('wm_componentMaterials', savedPrefs.components);
    AppStorage.setOrCreate<number>('wm_materialRev', 1);
    AppStorage.setOrCreate<AppMaterialLevel>(
      'wm_materialLevel',
      savedPrefs.components['titlebar'].materialLevel
    );
    AppStorage.setOrCreate<AppImmersiveStyle>(
      'wm_immersiveStyle',
      savedPrefs.components['dock'].immersiveStyle
    );
    AppStorage.setOrCreate<boolean>('isDarkMode', initialDark);
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onCreate filesDir=%{public}s theme=%{public}s', this.context.filesDir, savedMode);
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const mode = AppStorage.get<AppThemeMode>('wm_themeMode') ?? 'system';
    const isDark = mode === 'dark'
      ? true
      : (mode === 'light'
        ? false
        : newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    AppStorage.setOrCreate<boolean>('isDarkMode', isDark);
  }

  onDestroy(): void {
    // 销毁期彻底释放播放器、AVSession、长时任务、定时器与事件监听
    WhaleStore.get().release().catch(() => {});
    AppStorage.setOrCreate<common.UIAbilityContext | undefined>('abilityContext', undefined);
    AppStorage.setOrCreate<window.Window | null>('mainWindow', null);
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onDestroy');
  }

  /**
   * 同步状态栏、底部导航条与横屏挖孔区（left/right）避让区高度到 AppStorage（单位 vp），
   * 并同步屏幕虚拟像素比到 SmoothCorner 缓存，避免调用已废弃的全局 vp2px()。
   */
  private syncSafeAreas(win: window.Window): void {
    try {
      const uiCtx = win.getUIContext();
      SmoothCorner.setDensity(uiCtx.vp2px(1));
      const avoidTop = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const avoidBottom = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const avoidCutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const topVp = uiCtx.px2vp(avoidTop.topRect.height);
      const bottomVp = uiCtx.px2vp(avoidBottom.bottomRect.height);
      const leftVp = uiCtx.px2vp(avoidCutout.leftRect.width);
      const rightVp = uiCtx.px2vp(avoidCutout.rightRect.width);
      if (topVp >= 0) {
        AppStorage.setOrCreate<number>('topSafeVp', topVp);
      }
      if (bottomVp >= 0) {
        AppStorage.setOrCreate<number>('bottomSafeVp', bottomVp);
      }
      AppStorage.setOrCreate<number>('leftSafeVp', leftVp >= 0 ? leftVp : 0);
      AppStorage.setOrCreate<number>('rightSafeVp', rightVp >= 0 ? rightVp : 0);
    } catch (_err) {
      // Fallback safely before UIContext is ready.
    }
  }

  private updateBreakpoint(widthPx: number, heightPx: number, win: window.Window): void {
    try {
      const uiCtx = win.getUIContext();
      const widthVp = uiCtx.px2vp(widthPx);
      const heightVp = uiCtx.px2vp(heightPx);
      let bp: AppBreakpoint = 'sm';
      if (widthVp >= 840) {
        bp = 'lg';
      } else if (widthVp >= 600) {
        bp = 'md';
      }
      AppStorage.setOrCreate<AppBreakpoint>('breakpoint', bp);
      AppStorage.setOrCreate<number>('windowWidthVp', widthVp);
      if (heightVp > 0) {
        AppStorage.setOrCreate<number>('windowHeightVp', heightVp);
      }
    } catch (_err) {
      // Fallback safely before UIContext is ready.
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onWindowStageCreate');
    try {
      const win = windowStage.getMainWindowSync();
      this.mainWindow = win;
      AppStorage.setOrCreate<window.Window | null>('mainWindow', win);
      win.setWindowLayoutFullScreen(true).catch(() => {});
      const isDark = AppStorage.get<boolean>('isDarkMode') ?? false;
      this.applyStatusBarColor(isDark);
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleEntry', 'Window setup warning: %{public}s', JSON.stringify(err));
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'WhaleEntry', 'Failed to load pages/Index: %{public}s', JSON.stringify(err));
        return;
      }
      if (this.mainWindow !== null) {
        const win = this.mainWindow;
        try {
          const loadedProps = win.getWindowProperties();
          this.updateBreakpoint(loadedProps.windowRect.width, loadedProps.windowRect.height, win);
          // 必须在 loadContent 完成后读取 UIContext 并同步真实状态栏/底部导航条避让区，
          // 否则此前调用 getUIContext() 会抛错导致 topSafeVp 停留在 36vp 默认值。
          this.syncSafeAreas(win);
          win.on('windowSizeChange', (size: window.Size) => {
            this.updateBreakpoint(size.width, size.height, win);
            this.syncSafeAreas(win);
          });
          win.on('avoidAreaChange', () => {
            this.syncSafeAreas(win);
          });
        } catch (_err) {
          // Ignore if window properties are momentarily unavailable.
        }
      }
      hilog.info(DOMAIN, 'WhaleEntry', 'Loaded pages/Index');
    });
  }

  onWindowStageDestroy(): void {
    if (this.mainWindow !== null) {
      try {
        this.mainWindow.off('windowSizeChange');
        this.mainWindow.off('avoidAreaChange');
      } catch (_err) {
        // Ignore teardown race when window is already destroyed.
      }
      this.mainWindow = null;
    }
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onForeground');
    WhaleStore.get().syncAVSessionNow();
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onBackground');
    // 退至后台时强制校准一次实况窗元数据与播放进度，确保实况胶囊展示与 App 内播放完全一致
    WhaleStore.get().syncAVSessionNow();
  }
}
