import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

const DOMAIN = 0x0026;

export type AppBreakpoint = 'sm' | 'md' | 'lg';

/**
 * EntryAbility initializes global context/storage paths, tracks HarmonyOS responsive
 * width breakpoints (sm/md/lg), and loads the main ArkUI window stage.
 */
export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    AppStorage.setOrCreate('abilityContext', this.context);
    AppStorage.setOrCreate('filesDir', this.context.filesDir);
    AppStorage.setOrCreate<AppBreakpoint>('breakpoint', 'sm');
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onCreate filesDir=%{public}s', this.context.filesDir);
  }

  onDestroy(): void {
    if (this.mainWindow !== null) {
      try {
        this.mainWindow.off('windowSizeChange');
      } catch (_err) {
        // Ignore teardown race when window is already destroyed.
      }
      this.mainWindow = null;
    }
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onDestroy');
  }

  private updateBreakpoint(widthPx: number, win: window.Window): void {
    try {
      const uiCtx = win.getUIContext();
      const widthVp = uiCtx.px2vp(widthPx);
      let bp: AppBreakpoint = 'sm';
      if (widthVp >= 840) {
        bp = 'lg';
      } else if (widthVp >= 600) {
        bp = 'md';
      }
      AppStorage.setOrCreate<AppBreakpoint>('breakpoint', bp);
      AppStorage.setOrCreate<number>('windowWidthVp', widthVp);
    } catch (_err) {
      // Fallback safely before UIContext is ready.
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onWindowStageCreate');
    try {
      const win = windowStage.getMainWindowSync();
      this.mainWindow = win;
      win.setWindowLayoutFullScreen(true).catch(() => {});
      const props = win.getWindowProperties();
      this.updateBreakpoint(props.windowRect.width, win);
      const avoidTop = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const avoidBottom = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const uiCtx = win.getUIContext();
      AppStorage.setOrCreate<number>('topSafeVp', uiCtx.px2vp(avoidTop.topRect.height));
      AppStorage.setOrCreate<number>('bottomSafeVp', uiCtx.px2vp(avoidBottom.bottomRect.height));

      win.on('windowSizeChange', (size: window.Size) => {
        this.updateBreakpoint(size.width, win);
      });
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleEntry', 'Window setup warning: %{public}s', JSON.stringify(err));
    }

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'WhaleEntry', 'Failed to load pages/Index: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'WhaleEntry', 'Loaded pages/Index');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'WhaleEntry', 'Ability onBackground');
  }
}
