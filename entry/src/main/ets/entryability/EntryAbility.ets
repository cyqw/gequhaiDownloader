import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { PlaybackManager } from '../utils/PlaybackManager';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(0x0000, 'Gequhai', '%{public}s', 'Ability onCreate');
    // 提前注入上下文并准备媒体会话，保证后台播放与锁屏控制可用。
    PlaybackManager.getInstance().init(this.context);
  }

  onDestroy(): void {
    hilog.info(0x0000, 'Gequhai', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(0x0000, 'Gequhai', '%{public}s', 'Ability onWindowStageCreate');
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'Gequhai', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err) ?? '');
        return;
      }
      hilog.info(0x0000, 'Gequhai', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(0x0000, 'Gequhai', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(0x0000, 'Gequhai', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // 本地音源使用长时任务，进入后台时继续保持播放。
    hilog.info(0x0000, 'Gequhai', '%{public}s', 'Ability onBackground');
  }
}
