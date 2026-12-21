import { liveViewManager } from '@kit.LiveViewKit';
import { notificationManager } from '@kit.NotificationKit';
import { WantAgent, wantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TaskPhase, TaskState, isTerminal, phaseLabel, runningPercent } from '../model/TaskState';

const DOMAIN = 0x0001;
const TAG = 'WbLiveView';

/** 实况窗场景：进度类型（官方适用于 AI 任务、工具类应用） */
const EVENT_PROGRESS = 'PROGRESS';
/** 本应用内固定的实况窗 ID；同一时刻只展示一个任务 */
export const LIVE_VIEW_ID = 1001;
/** 进度条主色（WorkBuddy 品牌绿） */
const PROGRESS_COLOR = '#FF1FBF9A';
const PROGRESS_BG_COLOR = '#FFE8F5F0';

/** 实况窗操作结果 */
export enum LiveViewOp {
  /** 未执行（实况窗开关关闭或参数无效） */
  SKIPPED = 'skipped',
  /** 已创建 */
  STARTED = 'started',
  /** 已更新 */
  UPDATED = 'updated',
  /** 已结束 */
  STOPPED = 'stopped',
}

/** 胶囊文案：优先展示已执行步数，其次当前工具，都没有则显示阶段 */
function capsuleText(state: TaskState): string {
  if (state.steps.done > 0) {
    return `${state.steps.done} 步`;
  }
  if (state.currentTool.length > 0) {
    return state.currentTool;
  }
  return phaseLabel(state.phase);
}

/**
 * 实况窗管理器：把 TaskState 映射为 PROGRESS 类型实况窗并维护其生命周期。
 */
export class WbLiveView {
  private context: common.UIAbilityContext;
  private clickAgent: WantAgent | undefined = undefined;
  private activeSessionId: string = '';
  private started: boolean = false;
  private lastError: string = '';

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  /** 实况窗开关是否打开 */
  async isEnabled(): Promise<boolean> {
    try {
      return await liveViewManager.isLiveViewEnabled();
    } catch (err) {
      const e = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'isLiveViewEnabled failed: %{public}d %{public}s', e.code, e.message);
      return false;
    }
  }

  /** 当前是否已有活动实况窗 */
  isActive(): boolean {
    return this.started;
  }

  /** 最近一次失败的错误信息 */
  lastErrorMessage(): string {
    return this.lastError;
  }

  /** 当前实况窗对应的会话 ID */
  currentSessionId(): string {
    return this.activeSessionId;
  }

  /** 手动结束实况窗（例如用户点击停止） */
  /**
   * 系统侧当前是否已存在本 ID 的实况窗。
   * 进程被杀后重启时内存中的 started 标志会丢失，但系统侧实况窗仍可能存活，
   * 此时直接 startLiveView 会被拒绝（Repeat create live view），因此必须向系统查询。
   */
  private async existsInSystem(): Promise<boolean> {
    try {
      await liveViewManager.getActiveLiveView(LIVE_VIEW_ID);
      return true;
    } catch (err) {
      const e = err as BusinessError;
      hilog.info(DOMAIN, TAG, 'getActiveLiveView: none (code %{public}d)', e.code);
      return false;
    }
  }

  /**
   * 创建实况窗；若系统报已存在（进程重启后残留实例），先清理再重试一次。
   */
  private async startWithRetry(view: liveViewManager.LiveView): Promise<void> {
    try {
      await liveViewManager.startLiveView(view);
    } catch (err) {
      const e = err as BusinessError;
      // 1003500006：实况窗已存在（残留实例），清理后重试
      if (e.code !== 1003500006) {
        throw err as Error;
      }
      hilog.warn(DOMAIN, TAG, 'live view already exists, cleanup and retry');
      await this.close();
      try {
        await liveViewManager.startLiveView(view);
        return;
      } catch (retryErr) {
        const re = retryErr as BusinessError;
        // 残留实例处于“已结束但仍占位”的僵尸状态，stop 报 1003500010 无法清掉，
        // 此时才用删除全部通知的方式强制清理（会连带删掉长时任务通知）
        if (re.code !== 1003500006) {
          throw retryErr as Error;
        }
        hilog.warn(DOMAIN, TAG, 'still exists after stop, cancel all notifications and retry');
        await this.cancelAllNotifications();
        await liveViewManager.startLiveView(view);
      }
    }
  }

  /** 删除本应用全部通知（包括实况窗） */
  private async cancelAllNotifications(): Promise<void> {
    try {
      await notificationManager.cancelAll();
      hilog.info(DOMAIN, TAG, 'all notifications cancelled');
    } catch (err) {
      const e = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'cancelAllNotifications failed: %{public}d %{public}s', e.code, e.message);
    }
  }

  async close(): Promise<void> {
    if (!await this.existsInSystem()) {
      this.started = false;
      this.activeSessionId = '';
      return;
    }
    try {
      const view = await liveViewManager.getActiveLiveView(LIVE_VIEW_ID);
      // 系统返回的对象缺 sequence，而 stopLiveView 要求它是 number，否则 401；
      // 返回对象不可写、ArkTS 禁止对象展开，因此 JSON 深拷贝后再补 sequence
      const copy = JSON.parse(JSON.stringify(view)) as liveViewManager.LiveView;
      copy.sequence = LIVE_VIEW_ID;
      await liveViewManager.stopLiveView(copy);
    } catch (err) {
      const e = err as BusinessError;
      // 1003500010：实况窗已结束，目标已达成，不需要其他处理
      if (e.code === 1003500010) {
        hilog.info(DOMAIN, TAG, 'live view already ended');
      } else {
        hilog.warn(DOMAIN, TAG, 'stopLiveView failed, fallback to cancel notifications: %{public}d %{public}s',
          e.code, e.message);
        // 实况窗实质是一条特殊通知，删除全部通知可作为清理残留实例的兜底
        // 注意：这会连带删掉长时任务的常驻通知，只在 stop 真正失败时才这么做
        await this.cancelAllNotifications();
      }
    }
    this.started = false;
    this.activeSessionId = '';
  }

  /**
   * 应用任务状态：首次创建，之后更新，终态结束。
   * @returns 实际执行的操作
   */
  async apply(state: TaskState): Promise<LiveViewOp> {
    if (!await this.isEnabled()) {
      return LiveViewOp.SKIPPED;
    }
    const terminal = isTerminal(state.phase);
    const view = await this.build(state, terminal);
    if (terminal) {
      try {
        await liveViewManager.stopLiveView(view);
      } catch (err) {
        const e = err as BusinessError;
        this.lastError = `${e.code} ${e.message}`;
        hilog.error(DOMAIN, TAG, 'stopLiveView failed: %{public}d %{public}s', e.code, e.message);
        return LiveViewOp.SKIPPED;
      }
      this.started = false;
      this.activeSessionId = '';
      return LiveViewOp.STOPPED;
    }
    // 任务切换：先结束旧任务的实况窗
    if (this.started && this.activeSessionId !== state.sessionId) {
      await this.close();
    }
    try {
      if (!this.started) {
        await this.startWithRetry(view);
        this.started = true;
        this.activeSessionId = state.sessionId;
        return LiveViewOp.STARTED;
      }
      await liveViewManager.updateLiveView(view);
      return LiveViewOp.UPDATED;
    } catch (err) {
      const e = err as BusinessError;
      this.lastError = `${e.code} ${e.message}`;
      hilog.error(DOMAIN, TAG, 'apply failed: %{public}d %{public}s', e.code, e.message);
      return LiveViewOp.SKIPPED;
    }
  }

  /** 构造实况窗对象 */
  private async build(state: TaskState, terminal: boolean): Promise<liveViewManager.LiveView> {
    const title = terminal ? phaseLabel(state.phase) : state.title;
    const content: liveViewManager.RichText[] = terminal
      ? [{ text: state.detail }]
      : [
          { text: phaseLabel(state.phase), textColor: PROGRESS_COLOR },
          { text: `  ${state.steps.done > 0 ? `已执行 ${state.steps.done} 步` : state.currentTool}` },
        ];
    // 运行中不展示假完成度：进度条固定在低位，配合“已执行 N 步”文案表达“进行中”
    const layout: liveViewManager.ProgressLayout = {
      layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS,
      progress: terminal ? 100 : runningPercent(state),
      color: PROGRESS_COLOR,
      backgroundColor: PROGRESS_BG_COLOR,
      lineType: liveViewManager.LineType.LINE_TYPE_NORMAL_SOLID_LINE,
      indicatorType: liveViewManager.IndicatorType.INDICATOR_TYPE_UNDISPLAYED,
      // 进度类型实况窗要求 nodeIcons 必填；三张图标依次对应起点、进行中、完成
      nodeIcons: ['lv_node_start.png', 'lv_node_running.png', 'lv_node_done.png'],
    };
    // 胶囊在运行时要求 icon 与 backgroundColor 必填（类型声明中标为可选）
    // status 只有两种合法值：1=胶囊显示，-1=胶囊结束显示；终态传其他值会报 401 取值范围错误
    // agent 的 total 是“已发起的工具调用数”，会边执行边增长，done/total 恒接近 100%，
    // 不能当作完成度。运行中用不确定态（indeterminate），系统会显示滚动动效而不是假百分比；
    // 只有终态（已完成/失败）才显示 100%。
    const capsule: liveViewManager.ProgressCapsule = {
      type: liveViewManager.CapsuleType.CAPSULE_TYPE_PROGRESS,
      status: terminal ? -1 : 1,
      icon: 'lv_capsule_icon.png',
      backgroundColor: PROGRESS_COLOR,
      // indeterminate 配合 content：胶囊显示自定义文字而不是百分比
      indeterminate: !terminal,
      content: terminal ? phaseLabel(state.phase) : capsuleText(state),
      max: 100,
      progress: terminal ? 100 : runningPercent(state),
    };
    const view: liveViewManager.LiveView = {
      id: LIVE_VIEW_ID,
      event: EVENT_PROGRESS,
      // 创建时发出提醒（横幅/提示音），便于用户感知实况窗已出现
      isMute: false,
      liveViewData: {
        primary: {
          title: title,
          content: content,
          keepTime: terminal ? 5 : 0,
          clickAction: await this.getClickAgent(),
          layoutData: layout,
        },
        capsule: capsule,
      },
    };
    return view;
  }

  /** 点击实况窗进入应用首页 */
  private async getClickAgent(): Promise<WantAgent> {
    if (this.clickAgent) {
      return this.clickAgent;
    }
    try {
      const want: Want = {
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name,
      };
      const agentInfo: wantAgent.WantAgentInfo = {
        wants: [want],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      this.clickAgent = await wantAgent.getWantAgent(agentInfo);
      return this.clickAgent;
    } catch (err) {
      const e = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'getWantAgent failed: %{public}d %{public}s', e.code, e.message);
      throw err as Error;
    }
  }
}
