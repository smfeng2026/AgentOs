import { notificationManager } from '@kit.NotificationKit';
import { liveViewManager } from '@kit.LiveViewKit';
import { WantAgent, wantAgent, common, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TaskState, TaskPhase, Decision, isTerminal, phaseLabel, runningPercent } from '../../model/TaskState';
import { DECISION_EVENT } from './WbLiveView';
import { EVIDENCE_ACTION } from '../../data/WechatEvidence';

const DOMAIN = 0x0001;
const TAG = 'WbLiveCard';

/** 统一实况窗通知 ID：进度 / 决策 / 完成三模式共用同一个通知，避免出现两张卡 */
export const LIVE_CARD_NOTIFICATION_ID = 2002;
/** SceneBoard 侧 LiveType.DECISION（自定义决策模板 101，三模式共用） */
const LAYOUT_TYPE_DECISION = 101;
/** DecisionLayout.mode（系统侧 LiveDecisionMode）：0 决策 1 进度 2 完成 */
const DECISION_MODE_DECISION = 0;
const DECISION_MODE_PROGRESS = 1;
const DECISION_MODE_COMPLETE = 2;
/** LiveViewStatus：0 创建 1 增量更新 2 结束 3 全量更新 */
const LV_STATUS_CREATE = 0;
/** 已发布过的通知更新时必须用增量更新，重复用 0 会被系统拒绝（1600015 Repeat create or end） */
const LV_STATUS_UPDATE = 1;
/** DecisionLayout.status（LiveDecisionStatus）：0 待决策 1 已批准 2 已拒绝 */
const DECISION_STATUS_PENDING = 0;
const DECISION_STATUS_APPROVED = 1;
const DECISION_STATUS_REJECTED = 2;
/** CapsuleData.type：1 文本胶囊 3 进度胶囊；CapsuleData.status：1 显示 */
const CAPSULE_TYPE_TEXT = 1;
const CAPSULE_TYPE_PROGRESS = 3;
const CAPSULE_STATUS_SHOW = 1;
/** DecisionLayout.buttons 按钮样式（LiveDecisionButtonStyle）：1 主 2 次 3 危险 */
const BUTTON_STYLE_PRIMARY = 1;
const BUTTON_STYLE_SECONDARY = 2;
const BUTTON_STYLE_DANGEROUS = 3;
/** WorkBuddy 品牌绿 */
const BRAND_COLOR = '#FF1FBF9A';

/** PrimaryData.content 富文本段（系统侧 LiveRichTextModel.parse 的 JSON 格式） */
interface RichTextSeg {
  text: string;
  textColor?: string;
}

/** DecisionLayout.buttons JSON 数组元素（系统侧 LiveDecisionButtonModel） */
interface DecisionButtonJson {
  id: string;
  title: string;
  style: number;
}

/** 实况窗通知内容（SDK 类型定义没有声明 liveView 字段，按实际下发给系统侧的结构定义） */
interface LiveViewPayload {
  title: string;
  text: string;
  status: number;
  extraInfo: Record<string, Object>;
}

interface LiveViewContent {
  notificationContentType: notificationManager.ContentType;
  liveView: LiveViewPayload;
}

/** 实况窗展示模式 */
enum CardMode {
  /** 任务进度（DecisionLayout.mode=1，扩展区进度条 + 进度胶囊） */
  PROGRESS = 'progress',
  /** 决策交互（DecisionLayout.mode=0，问题文案 + 可点按钮） */
  DECISION = 'decision',
}

/** 胶囊文案：优先已执行步数，其次当前工具，都没有则显示阶段 */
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
 * 统一实况窗直发器（多模式单通知）。
 *
 * 一个通知 ID、一个自定义模板（DECISION=101）承载任务全生命周期的三种形态，
 * 由系统侧按每次更新的 DecisionLayout.mode 切换扩展区渲染：
 * - 进度：mode=1，固定区「阶段 · 步数」+ 扩展区进度条；
 * - 决策：mode=0，问题文案 + 等宽按钮，点选后原地刷「已选择」；
 * - 完成：mode=2，进度固定 100% + 状态标签。
 *
 * 走 notificationManager.publish + NOTIFICATION_CONTENT_LIVE_VIEW + extraInfo 通道，
 * 由 SceneBoard 侧 LiveNotificationOtherParser 解析。说明：该内容类型官方标注
 * 「仅系统应用可用」，demo 调测机上需将本 HAP 按系统应用签名安装。
 */
export class WbLiveCard {
  private context: common.UIAbilityContext;
  private clickAgent: WantAgent | undefined = undefined;
  /** 已选择的决策文案；非空时决策卡刷成「已选择」态 */
  private chosenLabel: string = '';
  /** 最近一次应用的决策信息，用于点选后原地回写状态 */
  private lastDecision: Decision | undefined = undefined;
  private lastSessionId: string = '';
  private sequence: number = 0;
  private lastError: string = '';
  /** 最近一次成功发布的内容指纹，相同则跳过重复推送 */
  private lastKey: string = '';
  /** 是否有已发布的实况窗（close 时据此决定是否需要 cancel） */
  private hasPublished: boolean = false;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  lastErrorMessage(): string {
    return this.lastError;
  }

  /** 当前是否有已发布的统一实况窗 */
  isActive(): boolean {
    return this.hasPublished;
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

  /**
   * 发布（或增量更新）统一实况窗：按 TaskState 自动选择进度/决策模板。
   * @param state 任务状态
   */
  async publish(state: TaskState): Promise<void> {
    const decision = state.decision;
    // 决策态（pending 且带决策信息）切换为 DECISION 模板，其余（含完成态）走 PROGRESS
    const isDecision = state.phase === TaskPhase.PENDING && decision !== undefined;
    const terminal = isTerminal(state.phase);
    // 内容指纹去重：Bridge 会对同一状态重复推送 task.update，相同内容不重发通知
    const key = isDecision
      ? `${state.sessionId}|${decision?.decisionId}|${this.chosenLabel}`
      : `${state.sessionId}|${terminal}|${state.phase}|${state.title}|${state.detail}|` +
        `${state.currentTool}|${state.steps.done}|${state.steps.total}`;
    if (key === this.lastKey) {
      return;
    }
    const prevKey = this.lastKey;
    // 同步占位：两条紧邻的重复推送会并发进入本函数，只占位不等待会让第二条也通过检查
    this.lastKey = key;
    if (decision !== undefined) {
      this.lastDecision = decision;
    } else if (!isDecision) {
      // 决策结束（新状态不带 decision）：清掉选择，回到进度模式
      this.chosenLabel = '';
      this.lastDecision = undefined;
    }
    this.lastSessionId = state.sessionId;

    const extraInfo: Record<string, Object> = {
      'id': LIVE_CARD_NOTIFICATION_ID,
      'event': state.sessionId,
      'subEvent': isDecision ? (decision?.decisionId ?? '') : '',
      'sequence': ++this.sequence,
      'isMute': 1,
    };
    let fallbackText = '';
    if (isDecision && decision !== undefined) {
      this.fillDecisionExtra(extraInfo, state, decision);
      fallbackText = `待决策 · 风险 ${decision.risk}`;
    } else {
      this.fillProgressExtra(extraInfo, state, terminal);
      fallbackText = capsuleText(state);
    }
    const liveViewContent: LiveViewContent = {
      notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_LIVE_VIEW,
      liveView: {
        // title/text 是基类 NotificationBasicContent 的必填字段（实况文案在 extraInfo 的
        // PrimaryData.* 里，这里填兜底值防止通知中心在无实况渲染能力时展示空白）
        title: isDecision ? '需要你的决定' : state.title,
        text: fallbackText,
        status: this.hasPublished ? LV_STATUS_UPDATE : LV_STATUS_CREATE,
        extraInfo: extraInfo,
      },
    };
    // SDK 类型定义没有声明 liveView 字段（系统侧按 extraInfo 解析），这里先组装再转换
    const content = JSON.parse(JSON.stringify(liveViewContent)) as notificationManager.NotificationContent;
    const request: notificationManager.NotificationRequest = {
      id: LIVE_CARD_NOTIFICATION_ID,
      notificationSlotType: notificationManager.SlotType.LIVE_VIEW,
      wantAgent: await this.getClickAgent(),
      content: content,
    };
    try {
      await notificationManager.publish(request);
      this.hasPublished = true;
      hilog.info(DOMAIN, TAG, 'live card published, mode: %{public}s', isDecision ? 'decision' : 'progress');
    } catch (err) {
      const e = err as BusinessError;
      // 发布失败回滚指纹占位，允许后续重试
      this.lastKey = prevKey;
      this.lastError = `${e.code} ${e.message}`;
      hilog.error(DOMAIN, TAG, 'publish failed: %{public}d %{public}s', e.code, e.message);
      throw err as Error;
    }
  }

  /** 填充决策模式（DECISION=101）契约键 */
  private fillDecisionExtra(extraInfo: Record<string, Object>, state: TaskState, decision: Decision): void {
    const buttons: DecisionButtonJson[] = [];
    if (this.chosenLabel.length === 0) {
      if (decision.type === 'choice') {
        buttons.push({ id: EVIDENCE_ACTION + decision.decisionId,
          title: '补充微信截图', style: BUTTON_STYLE_PRIMARY });
      }
      for (let i = 0; i < decision.options.length; i++) {
        const opt = decision.options[i];
        buttons.push({
          id: opt.action,
          title: opt.label,
          style: opt.action === 'reject' || opt.action === 'deny'
            ? BUTTON_STYLE_DANGEROUS
            : (i === 0 && decision.type !== 'choice' ? BUTTON_STYLE_PRIMARY : BUTTON_STYLE_SECONDARY),
        });
      }
    }
    const status = this.chosenLabel.length === 0 ? DECISION_STATUS_PENDING
      : (this.chosenLabel === '拒绝' ? DECISION_STATUS_REJECTED : DECISION_STATUS_APPROVED);
    const tag = this.chosenLabel.length > 0
      ? `已选择 · ${this.chosenLabel}`
      : `待决策 · 风险 ${decision.risk}`;
    const content: RichTextSeg[] = [
      { text: decision.prompt },
    ];
    extraInfo['LayoutData.layoutType'] = LAYOUT_TYPE_DECISION;
    extraInfo['DecisionLayout.mode'] = DECISION_MODE_DECISION;
    extraInfo['PrimaryData.title'] = '需要你的决定';
    extraInfo['PrimaryData.content'] = JSON.stringify(content);
    extraInfo['DecisionLayout.status'] = status;
    extraInfo['DecisionLayout.tag'] = tag;
    extraInfo['DecisionLayout.buttons'] = JSON.stringify(buttons);
    extraInfo['DecisionLayout.buttonColumns'] = 2;
    extraInfo['CapsuleData.type'] = CAPSULE_TYPE_TEXT;
    extraInfo['CapsuleData.status'] = CAPSULE_STATUS_SHOW;
    extraInfo['CapsuleData.backgroundColor'] = BRAND_COLOR;
    extraInfo['CapsuleData.isContentDisplayed'] = true;
    extraInfo['TextCapsule.title'] = this.chosenLabel.length > 0 ? '已选择' : '待决策';
    extraInfo['TextCapsule.content'] = 'WorkBuddy';
  }

  /**
   * 填充进度/完成模式契约键：layoutType 固定 DECISION(101)，靠 DecisionLayout.mode 切换。
   * 系统侧按 PrimaryData.content 渲染固定区文案（阶段 · 步数），按 mode 在扩展区渲染进度条。
   * 终态走完成模式（mode=2），进度固定 100% 并附 tag。
   */
  private fillProgressExtra(extraInfo: Record<string, Object>, state: TaskState, terminal: boolean): void {
    const percent = terminal ? 100 : runningPercent(state);
    const stepText = terminal
      ? `步骤 ${state.steps.done}/${state.steps.total}`
      : `已执行 ${state.steps.done} 步`;
    const midText = state.currentTool.length > 0
      ? `工具：${state.currentTool} · ${stepText}`
      : stepText;
    // 系统对 content 段数/总长有限制（4 段会报 401），固定 3 段
    const content: RichTextSeg[] = [
      { text: phaseLabel(state.phase), textColor: BRAND_COLOR },
      { text: ` · ${midText}` },
      { text: `\n${state.detail}` },
    ];
    extraInfo['LayoutData.layoutType'] = LAYOUT_TYPE_DECISION;
    extraInfo['DecisionLayout.mode'] = terminal ? DECISION_MODE_COMPLETE : DECISION_MODE_PROGRESS;
    extraInfo['DecisionLayout.progress'] = percent;
    extraInfo['DecisionLayout.progressColor'] = BRAND_COLOR;
    if (terminal) {
      extraInfo['DecisionLayout.tag'] = phaseLabel(state.phase);
    }
    extraInfo['PrimaryData.title'] = state.title;
    extraInfo['PrimaryData.content'] = JSON.stringify(content);
    extraInfo['CapsuleData.type'] = terminal ? CAPSULE_TYPE_TEXT : CAPSULE_TYPE_PROGRESS;
    extraInfo['CapsuleData.status'] = CAPSULE_STATUS_SHOW;
    extraInfo['CapsuleData.backgroundColor'] = BRAND_COLOR;
    extraInfo['CapsuleData.isContentDisplayed'] = true;
    if (terminal) {
      extraInfo['TextCapsule.title'] = phaseLabel(state.phase);
      extraInfo['TextCapsule.content'] = 'WorkBuddy';
    } else {
      extraInfo['ProgressCapsule.max'] = 100;
      extraInfo['ProgressCapsule.progress'] = percent;
      extraInfo['ProgressCapsule.indeterminate'] = false;
      extraInfo['ProgressCapsule.content'] = capsuleText(state);
    }
  }

  /**
   * 用户点选后回写：决策卡原地刷成已批准/已拒绝（按钮撤下），并保留在卡上。
   * @param action 按钮 id（approve/reject 等）
   * @param label 选项文案
   */
  async applyChoice(action: string, label: string): Promise<void> {
    if (this.lastDecision === undefined || label.length === 0) {
      return;
    }
    this.chosenLabel = label;
    const state: TaskState = {
      sessionId: this.lastSessionId,
      title: '需要你的决定',
      phase: TaskPhase.PENDING,
      currentTool: '',
      detail: '',
      steps: { done: 0, total: 0 },
      lastEventAt: Date.now(),
      decision: this.lastDecision,
    };
    hilog.info(DOMAIN, TAG, 'applyChoice: %{public}s / %{public}s', action, label);
    await this.publish(state);
  }

  /** 结束实况窗（删除通知）；未发布过时仅重置内存状态 */
  async close(force: boolean = false): Promise<void> {
    this.chosenLabel = '';
    this.lastDecision = undefined;
    this.lastKey = '';
    if (!this.hasPublished && !force) {
      return;
    }
    this.hasPublished = false;
    try {
      await notificationManager.cancel(LIVE_CARD_NOTIFICATION_ID);
      hilog.info(DOMAIN, TAG, 'live card cancelled');
    } catch (err) {
      const e = err as BusinessError;
      hilog.warn(DOMAIN, TAG, 'cancel failed: %{public}d %{public}s', e.code, e.message);
    }
  }

  /**
   * 整卡/按钮共用 WantAgent：SEND_COMMON_EVENT 静默投递公共事件到应用进程。
   * 按钮点击时系统侧 VM 会以 TriggerInfo.extraInfos 追加 decisionButtonId 等参数。
   */
  private async getClickAgent(): Promise<WantAgent> {
    if (this.clickAgent) {
      return this.clickAgent;
    }
    const params: Record<string, Object> = {
      'wbPage': 'card',
      'wbAction': 'open',
    };
    const want: Want = {
      action: DECISION_EVENT,
      parameters: params,
    };
    const agentInfo: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.SEND_COMMON_EVENT,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    this.clickAgent = await wantAgent.getWantAgent(agentInfo);
    return this.clickAgent;
  }
}
