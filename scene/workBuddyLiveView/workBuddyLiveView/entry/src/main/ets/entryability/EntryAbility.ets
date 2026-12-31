import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { DECISION_EVENT } from '../liveview/system/WbLiveView';
import { EVIDENCE_ACTION } from '../data/WechatEvidence';

const DOMAIN = 0x0000;
const TAG = 'testTag';

export default class EntryAbility extends UIAbility {
  /** 决策按钮公共事件订阅者：按钮点击静默投递到这里，不会拉起界面 */
  private decisionSubscriber: commonEventManager.CommonEventSubscriber | undefined = undefined;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, TAG, 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onCreate');
    this.handleDecisionWant(want);
    this.subscribeDecisionEvent();
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onNewWant');
    this.handleDecisionWant(want);
  }

  /** 接收实况窗决策卡按钮的后台投递（锁屏卡 postCardAction / START_ABILITY 路径） */
  private handleDecisionWant(want: Want): void {
    const params = want.parameters;
    if (params && params['wbPage'] === 'decision') {
      const action = String(params['wbAction'] ?? '');
      const label = String(params['wbLabel'] ?? '');
      hilog.info(DOMAIN, TAG, 'decision want received action=%{public}s label=%{public}s', action, label);
      AppStorage.setOrCreate('wbDecisionLabel', label);
      AppStorage.setOrCreate('wbDecisionAction', action);
    }
  }

  /**
   * 订阅决策按钮的静默回传事件。
   * 桌面侧（SceneBoard）点击卡片上的决策按钮后，用 SEND_COMMON_EVENT 类型的 WantAgent 触发这里的订阅者，
   * 不启动任何界面；应用进程需存活（本 demo 用 DATA_TRANSFER 长时任务保活）。
   */
  private async subscribeDecisionEvent(): Promise<void> {
    try {
      const subscriber = await commonEventManager.createSubscriber({ events: [DECISION_EVENT] });
      this.decisionSubscriber = subscriber;
      commonEventManager.subscribe(subscriber, (err: BusinessError, data: commonEventManager.CommonEventData) => {
        if (err) {
          hilog.error(DOMAIN, TAG, 'decision event err: %{public}d %{public}s', err.code, err.message);
          return;
        }
        this.handleDecisionEvent(data);
      });
      hilog.info(DOMAIN, TAG, 'subscribe decision event %{public}s success', DECISION_EVENT);
    } catch (err) {
      const e = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'subscribe decision event failed: %{public}d %{public}s', e.code, e.message);
    }
  }

  /**
   * 处理桌面侧静默回传：
   * - 决策按钮点击：桌面侧把 TriggerInfo.extraInfos 合并进 parameters，带 decisionButtonId；
   * - 整卡点击：只有 WantAgent 自带的 parameters（wbPage=card），应用自行打开首页。
   */
  private handleDecisionEvent(data: commonEventManager.CommonEventData): void {
    const params = data.parameters;
    if (!params) {
      return;
    }
    const buttonId: Object | undefined = params['decisionButtonId'];
    if (typeof buttonId === 'string' && buttonId.length > 0) {
      if (buttonId.startsWith(EVIDENCE_ACTION)) {
        this.context.startAbility({
          bundleName: this.context.abilityInfo.bundleName,
          abilityName: this.context.abilityInfo.name,
          parameters: { wbPage: 'decision', wbAction: buttonId }
        }).catch((err: BusinessError) => {
          hilog.warn(DOMAIN, TAG, 'open evidence scene failed: %{public}d', err.code);
        });
        return;
      }
      hilog.info(DOMAIN, TAG, 'decision button received id=%{public}s', buttonId);
      // 先写 label 再写 action：Index 页面 @Watch('onCardDecision') 监听的是 action
      AppStorage.setOrCreate('wbDecisionLabel', '');
      AppStorage.setOrCreate('wbDecisionAction', buttonId);
      return;
    }
    const wbPage: Object | undefined = params['wbPage'];
    if (typeof wbPage === 'string' && wbPage === 'card') {
      hilog.info(DOMAIN, TAG, 'card click received, open app');
      this.context.startAbility({
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name,
      }).catch((err: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'open app failed: %{public}d %{public}s', err.code, err.message);
      });
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onDestroy');
    if (this.decisionSubscriber !== undefined) {
      commonEventManager.unsubscribe(this.decisionSubscriber,
        (err: BusinessError) => {
          if (err) {
            hilog.warn(DOMAIN, TAG, 'unsubscribe decision event failed: %{public}d', err.code);
          }
        });
      this.decisionSubscriber = undefined;
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onBackground');
  }
}
