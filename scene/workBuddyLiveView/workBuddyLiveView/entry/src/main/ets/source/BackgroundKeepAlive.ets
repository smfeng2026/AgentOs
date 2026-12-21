import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, Want, wantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0001;
const TAG = 'WbKeepAlive';

/**
 * 后台保活：申请 DATA_TRANSFER 长时任务，让状态轮询在应用退到后台后继续运行。
 * 约束：必须在前台申请；申请成功后通知栏会出现常驻通知；任务结束后应立即释放。
 */
export class BackgroundKeepAlive {
  private readonly context: common.Context;
  private readonly abilityName: string;
  private readonly bundleName: string;
  private running: boolean = false;
  private lastError: string = '';

  constructor(context: common.Context, bundleName: string, abilityName: string) {
    this.context = context;
    this.bundleName = bundleName;
    this.abilityName = abilityName;
  }

  isRunning(): boolean {
    return this.running;
  }

  lastErrorMessage(): string {
    return this.lastError;
  }

  /** 申请长时任务；已申请或申请成功返回 true */
  async start(): Promise<boolean> {
    if (this.running) {
      return true;
    }
    try {
      const want: Want = {
        bundleName: this.bundleName,
        abilityName: this.abilityName,
      };
      const agentInfo: wantAgent.WantAgentInfo = {
        wants: [want],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const agent = await wantAgent.getWantAgent(agentInfo);
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER,
        agent
      );
      this.running = true;
      this.lastError = '';
      hilog.info(DOMAIN, TAG, 'background running started');
      return true;
    } catch (err) {
      const e = err as BusinessError;
      this.running = false;
      this.lastError = `${e.code} ${e.message}`;
      hilog.error(DOMAIN, TAG, 'start failed: %{public}d %{public}s', e.code, e.message);
      return false;
    }
  }

  /** 释放长时任务 */
  async stop(): Promise<void> {
    if (!this.running) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      this.running = false;
      this.lastError = '';
      hilog.info(DOMAIN, TAG, 'stop ok');
    } catch (err) {
      const e = err as BusinessError;
      this.lastError = `${e.code} ${e.message}`;
      hilog.warn(DOMAIN, TAG, 'stop failed: %{public}d %{public}s', e.code, e.message);
    }
  }
}
