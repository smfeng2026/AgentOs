import { liveViewManager } from '@kit.LiveViewKit';
import { notificationManager } from '@kit.NotificationKit';
import { WantAgent, wantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TaskState, TaskPhase, DecisionOption, isTerminal, phaseLabel, runningPercent } from '../model/TaskState';

const DOMAIN = 0x0001;
const TAG = 'WbLiveView';

/** 实况窗场景：进度类型（官方适用于 AI 任务、工具类应用） */
const EVENT_PROGRESS = 'PROGRESS';
/** 本应用内固定的实况窗 ID；同一时刻只展示一个任务 */
export const LIVE_VIEW_ID = 1001;
/** 进度条主色（WorkBuddy 品牌绿） */
const PROGRESS_COLOR = '#FF1FBF9A';
const PROGRESS_BG_COLOR = '#FFE8F5F0';
/** 决策态主题色（沿用品牌绿，单一强调色，图标/胶囊不灰） */
const DECISION_COLOR = '#FF1FBF9A';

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
  /** 最近一次已成功应用的状态指纹，相同则跳过重复更新 */
  private lastAppliedKey: string = '';
  /** 最近一次应用的状态是否为终态（完成态保留期间不被 idle 清理） */
  private lastTerminal: boolean = false;
  /** 决策卡延迟重抓定时器：等扩展页渲染好按钮后再让系统重抓快照 */
  private recaptureTimer: number = -1;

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

  /** 最近一次应用的状态是否为终态（完成态正在保留） */
  isLastTerminal(): boolean {
    return this.started && this.lastTerminal;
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
    if (this.recaptureTimer !== -1) {
      clearTimeout(this.recaptureTimer);
      this.recaptureTimer = -1;
    }
    if (!await this.existsInSystem()) {
      this.started = false;
      this.activeSessionId = '';
      this.lastAppliedKey = '';
      this.lastTerminal = false;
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
    this.lastAppliedKey = '';
    this.lastTerminal = false;
  }

  /**
   * 应用任务状态：首次创建，之后静默更新；终态不结束，保留完成态等待新任务。
   * @returns 实际执行的操作
   */
  async apply(state: TaskState): Promise<LiveViewOp> {
    if (!await this.isEnabled()) {
      return LiveViewOp.SKIPPED;
    }
    const terminal = isTerminal(state.phase);
    // 内容指纹去重：状态未变时不重复推送，避免无谓刷新
    const key = `${state.sessionId}|${state.phase}|${state.title}|${state.detail}|` +
      `${state.currentTool}|${state.steps.done}|${state.steps.total}`;
    if (this.started && key === this.lastAppliedKey) {
      return LiveViewOp.SKIPPED;
    }
    const creating = !this.started;
    const view = await this.build(state, terminal, creating);
    // 任务切换：先结束旧任务的实况窗（含上一任务保留的完成态）
    if (this.started && this.activeSessionId !== state.sessionId) {
      await this.close();
    }
    try {
      if (!this.started) {
        await this.startWithRetry(view);
        this.started = true;
        this.activeSessionId = state.sessionId;
        this.lastAppliedKey = key;
        this.lastTerminal = terminal;
        return LiveViewOp.STARTED;
      }
      try {
        await liveViewManager.updateLiveView(view);
      } catch (updateErr) {
        const ue = updateErr as BusinessError;
        // 实例可能已被系统清理（如超时/参数拒绝后），重新创建一次
        hilog.warn(DOMAIN, TAG, 'update failed (%{public}d), recreate: %{public}s', ue.code, ue.message);
        this.started = false;
        await this.startWithRetry(view);
        this.activeSessionId = state.sessionId;
      }
      this.lastAppliedKey = key;
      this.lastTerminal = terminal;
      return LiveViewOp.UPDATED;
    } catch (err) {
      const e = err as BusinessError;
      this.lastError = `${e.code} ${e.message}`;
      hilog.error(DOMAIN, TAG, 'apply failed: %{public}d %{public}s', e.code, e.message);
      return LiveViewOp.SKIPPED;
    }
  }

  /** 决策态：延迟强制重抓扩展区快照。创建瞬间系统抓快照早于页面状态赋值，按钮会漏抓。 */
  private maybeRecapture(state: TaskState, terminal: boolean): void {
    if (state.phase !== TaskPhase.PENDING || state.decision === undefined) {
      return;
    }
    if (this.recaptureTimer !== -1) {
      clearTimeout(this.recaptureTimer);
    }
    this.recaptureTimer = setTimeout(() => {
      this.recaptureTimer = -1;
      this.recapture(state, terminal);
    }, 800);
  }

  /** 重建式重抓：updateLiveView 会触发权益校验报 1003500005，改用 close+start 强制扩展页全新渲染，
   *  让系统抓到已渲染好选项按钮的扩展区快照。 */
  private async recapture(state: TaskState, terminal: boolean): Promise<void> {
    if (!this.started || !await this.isEnabled()) {
      return;
    }
    try {
      const view = await this.build(state, terminal, false);
      await liveViewManager.updateLiveView(view);
      hilog.info(DOMAIN, TAG, 'decision recapture updated');
    } catch (err) {
      const e = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'recapture update failed (%{public}d), recreate', e.code);
      try {
        await this.close();
        const view = await this.build(state, terminal, true);
        await this.startWithRetry(view);
        this.started = true;
        this.activeSessionId = state.sessionId;
      } catch (e2) {
        hilog.warn(DOMAIN, TAG, 'recapture recreate failed');
      }
    }
  }

  /** 构造实况窗对象；creating 决定是否发出提醒（更新一律静默） */
  private async build(state: TaskState, terminal: boolean, creating: boolean): Promise<liveViewManager.LiveView> {
    // 决策态（pending 且带决策信息）切换为决策模板
    const isDecision = state.phase === TaskPhase.PENDING && state.decision !== undefined;
    const decision = state.decision;
    // 标题：决策态用「需要你的决定」，其余与 App 内卡片一致
    const title = isDecision ? '需要你的决定' : state.title;
    const stepText = terminal
      ? `步骤 ${state.steps.done}/${state.steps.total}`
      : `已执行 ${state.steps.done} 步`;
    // 系统对 content 段数/总长有限制（4 段会报 401），固定 3 段：阶段 / 工具+步数 / 详情
    const midText = state.currentTool.length > 0
      ? `工具：${state.currentTool} · ${stepText}`
      : stepText;
    let content: liveViewManager.RichText[];
    if (isDecision && decision) {
      // 问题交给扩展区滚动行显示，固定区只留状态+风险，避免内容重复
      content = [
        { text: '待决策', textColor: DECISION_COLOR },
        { text: ` · 风险 ${decision.risk}` },
        { text: ' · 请选择' },
      ];
    } else {
      content = [
        { text: phaseLabel(state.phase), textColor: PROGRESS_COLOR },
        { text: ` · ${midText}` },
        { text: `\n${state.detail}` },
      ];
    }
    // 决策态：自定义扩展区（CustomLayout）渲染决策卡；其余用 PROGRESS 进度布局
    let layoutData: liveViewManager.ProgressLayout | liveViewManager.CustomLayout;
    let capsule: liveViewManager.TextCapsule | liveViewManager.ProgressCapsule;
    let extensionData: liveViewManager.ExtensionData | undefined = undefined;
    if (isDecision && decision) {
      // 保留 CustomLayout 自定义卡（显示问题），选项改用系统 serviceButtons（可点，非快照）
      const buttons: liveViewManager.ServiceButton[] = [];
      for (let i = 0; i < decision.options.length && i < 3; i++) {
        const opt = decision.options[i];
        buttons.push({ name: opt.label, clickAction: await this.getOptionAgent(state, opt) });
      }
      const abilityParams: Record<string, string> = {
        'prompt': decision.prompt,
        'risk': decision.risk,
        'optionsJson': JSON.stringify(decision.options),
        'nonce': String(Date.now()),
      };
      const customLayout: liveViewManager.CustomLayout = {
        layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_CUSTOM,
        abilityName: 'WbCardExtension',
        abilityParameters: abilityParams,
        serviceButtons: buttons,
        isServiceButtonsDisplayed: true,
      };
      layoutData = customLayout;
      // 官方约束：serviceButtons 需同时配辅助区 extensionData.clickAction 才渲染
      extensionData = {
        type: liveViewManager.ExtensionType.EXTENSION_TYPE_COMMON_TEXT,
        text: '请选择',
        clickAction: await this.getClickAgent(),
      };
      const textCapsule: liveViewManager.TextCapsule = {
        type: liveViewManager.CapsuleType.CAPSULE_TYPE_TEXT,
        status: 1,
        icon: 'lv_capsule_icon.png',
        backgroundColor: DECISION_COLOR,
        // 运行时 title 必填（d.ts 标可选），缺失会报 401
        title: '待决策',
        content: 'WorkBuddy',
      };
      capsule = textCapsule;
    } else {
      // 运行中不展示假完成度：进度条配合“已执行 N 步”表达进行中；终态才 100%
      const layout: liveViewManager.ProgressLayout = {
        layoutType: liveViewManager.LayoutType.LAYOUT_TYPE_PROGRESS,
        progress: terminal ? 100 : runningPercent(state),
        color: PROGRESS_COLOR,
        backgroundColor: PROGRESS_BG_COLOR,
        lineType: liveViewManager.LineType.LINE_TYPE_NORMAL_SOLID_LINE,
        indicatorType: liveViewManager.IndicatorType.INDICATOR_TYPE_UNDISPLAYED,
        nodeIcons: ['lv_node_start.png', 'lv_node_running.png', 'lv_node_done.png'],
      };
      layoutData = layout;
      const progressCapsule: liveViewManager.ProgressCapsule = {
        type: liveViewManager.CapsuleType.CAPSULE_TYPE_PROGRESS,
        status: 1,
        icon: 'lv_capsule_icon.png',
        backgroundColor: PROGRESS_COLOR,
        indeterminate: !terminal,
        content: terminal ? phaseLabel(state.phase) : capsuleText(state),
        max: 100,
        progress: terminal ? 100 : runningPercent(state),
      };
      capsule = progressCapsule;
    }
    const primary: liveViewManager.PrimaryData = {
      title: title,
      content: content,
      keepTime: 3600,
      clickAction: await this.getClickAgent(),
      layoutData: layoutData,
    };
    if (extensionData) {
      primary.extensionData = extensionData;
    }
    // 决策态：挂锁屏沉浸扩展（实时渲染，问题滚动 + 按钮就地可点）
    if (isDecision && decision) {
      primary.liveViewLockScreenAbilityName = 'WbLockScreenExtension';
      const lockParams: Record<string, string> = {
        'prompt': decision.prompt,
        'risk': decision.risk,
        'optionsJson': JSON.stringify(decision.options),
      };
      primary.liveViewLockScreenAbilityParameters = lockParams;
    }
    const view: liveViewManager.LiveView = {
      id: LIVE_VIEW_ID,
      event: EVENT_PROGRESS,
      // 仅创建时提醒；更新一律静默
      isMute: !creating,
      liveViewData: {
        primary: primary,
        capsule: capsule,
      },
    };
    return view;
  }

  /** 决策选项按钮的 WantAgent：跳转 App 并携带选项参数 */
  private async getOptionAgent(state: TaskState, option: DecisionOption): Promise<WantAgent> {
    const params: Record<string, Object> = {
      'wbPage': 'decision',
      'wbAction': option.action,
      'wbDecisionId': state.decision !== undefined ? state.decision.decisionId : '',
    };
    const want: Want = {
      bundleName: this.context.abilityInfo.bundleName,
      abilityName: this.context.abilityInfo.name,
      parameters: params,
    };
    const agentInfo: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    return await wantAgent.getWantAgent(agentInfo);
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
