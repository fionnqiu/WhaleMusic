import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0026;

/**
 * Manages the HarmonyOS continuous background task (`AUDIO_PLAYBACK`) so music
 * continues smoothly when WhaleMusic moves to the background or the screen locks.
 */
export class BackgroundTaskHelper {
  private active: boolean = false;

  async start(context: common.UIAbilityContext | undefined): Promise<void> {
    if (this.active || context === undefined) {
      return;
    }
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
      hilog.warn(DOMAIN, 'WhaleBgTask', 'stopBackgroundRunning warning: %{public}s', JSON.stringify(err));
    }
  }
}
