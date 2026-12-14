import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
      this.setupImmersive(windowStage);
    });
  }

  // 沉浸式：内容铺满整屏，延伸到状态栏和底部导航条下面。
  // 窗口调用放在 loadContent 回调里，避免窗口尚未就绪时报 1300002。
  private setupImmersive(windowStage: window.WindowStage): void {
    let win: window.Window;
    try {
      win = windowStage.getMainWindowSync();
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'getMainWindowSync failed: %{public}s', JSON.stringify(err));
      return;
    }

    try {
      win.setWindowBackgroundColor('#06080C');
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'setWindowBackgroundColor failed: %{public}s', JSON.stringify(err));
    }

    win.setWindowLayoutFullScreen(true).then(() => {
      hilog.info(DOMAIN, 'testTag', 'layout fullscreen on');
      this.publishInsets(win);
    }).catch((err: Error) => {
      hilog.warn(DOMAIN, 'testTag', 'setWindowLayoutFullScreen failed: %{public}s', err.message);
      this.publishInsets(win);
    });

    // 沉浸式：隐藏状态栏和底部导航条，让画面铺满整屏（相机类应用的标准做法）。
    // 隐藏后安全区高度归零，页面内容自动占满全屏。
    win.setSpecificSystemBarEnabled('status', false).catch((err: Error) => {
      hilog.warn(DOMAIN, 'testTag', 'hide status bar failed: %{public}s', err.message);
    });
    win.setSpecificSystemBarEnabled('navigation', false).catch((err: Error) => {
      hilog.warn(DOMAIN, 'testTag', 'hide navigation bar failed: %{public}s', err.message);
    });

    try {
      win.on('avoidAreaChange', (data: window.AvoidAreaOptions) => {
        if (data.type === window.AvoidAreaType.TYPE_SYSTEM) {
          AppStorage.setOrCreate('topInsetPx', data.area.topRect.height);
        } else if (data.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
          AppStorage.setOrCreate('bottomInsetPx', data.area.bottomRect.height);
        }
      });
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'avoidAreaChange subscribe failed: %{public}s', JSON.stringify(err));
    }
  }

  // 安全区高度（px）放进 AppStorage，页面用 px2vp 换算后给内容留白
  private publishInsets(win: window.Window): void {
    try {
      const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      hilog.info(DOMAIN, 'testTag', 'avoid system top=%{public}d bottom=%{public}d, nav bottom=%{public}d, cutout top=%{public}d',
        system.topRect.height, system.bottomRect.height, nav.bottomRect.height, cutout.topRect.height);
      AppStorage.setOrCreate('topInsetPx', system.topRect.height);
      AppStorage.setOrCreate('bottomInsetPx', nav.bottomRect.height);
    } catch (err) {
      hilog.warn(DOMAIN, 'testTag', 'publishInsets failed: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}
