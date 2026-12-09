import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0026;

/**
 * Manages the HarmonyOS continuous background task (`AUDIO_PLAYBACK`) so music
 * continues smoothly when WhaleMusic moves to the background or the screen locks.
 * Listens for `continuousTaskCancel` so internal `active` state never drifts out of sync.
 */
export class BackgroundTaskHelper {
  private active: boolean = false;
  private cancelListenerRegistered: boolean = false;
  private readonly onCancelCallback = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
    this.active = false;
    hilog.info(DOMAIN, 'WhaleBgTask', 'Continuous task cancelled by system id=%{public}d reason=%{public}d', info.id, info.reason);
  };

  private ensureCancelListener(): void {
    if (this.cancelListenerRegistered) {
      return;
    }
    try {
      backgroundTaskManager.on('continuousTaskCancel', this.onCancelCallback);
      this.cancelListenerRegistered = true;
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleBgTask', 'Register continuousTaskCancel warning: %{public}s', JSON.stringify(err));
    }
  }

  async start(context: common.UIAbilityContext | undefined): Promise<void> {
    if (this.active || context === undefined) {
      return;
    }
    this.ensureCancelListener();
    try {
      const wantInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: context.abilityInfo.bundleName,
            abilityName: context.abilityInfo.name
          }
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(wantInfo);
      await backgroundTaskManager.startBackgroundRunning(
        context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
        agent
      );
      this.active = true;
      hilog.info(DOMAIN, 'WhaleBgTask', 'Background audio playback task started');
    } catch (err) {
      hilog.warn(DOMAIN, 'WhaleBgTask', 'startBackgroundRunning skipped: %{public}s', JSON.stringify(err));
    }
  }

  async stop(context: common.UIAbilityContext | undefined): Promise<void> {
    if (!this.active || context === undefined) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(context);
      this.active = false;
      hilog.info(DOMAIN, 'WhaleBgTask', 'Background audio playback task stopped');
    } catch (err) {
      this.active = false;
      hilog.warn(DOMAIN, 'WhaleBgTask', 'stopBackgroundRunning warning: %{public}s', JSON.stringify(err));
    }
  }

  async release(context: common.UIAbilityContext | undefined): Promise<void> {
    await this.stop(context);
    if (this.cancelListenerRegistered) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', this.onCancelCallback);
      } catch (_err) {
        // Ignore teardown unregister errors.
      }
      this.cancelListenerRegistered = false;
    }
  }
}
