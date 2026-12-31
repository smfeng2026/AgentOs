import { isTerminal, TaskPhase, TaskState, taskKeyOf } from '../model/TaskState';
import { TaskEvent, taskStateFromEvent } from './TaskStateManager';

/** 是否为账单核对类任务：优先采用 Bridge 下发的标记，缺失时按标题判断 */
export function isMonthlyBilling(task: TaskState): boolean {
  return task.billingTask ?? /(?:月[度结]|全年|年度|今年|20\d{2}\s*年).*(?:账单|对[账帐]|账务|核对)|(?:核对|核实|比对|对一遍|对一下|对一对).*(?:账单|回款|应收|实收|账务)|(?:账单|对[账帐]|账务|回款|应收|实收).*(?:核对|核实|比对|对一遍|对一下|对一对|重新计算|按月)|按月.*(?:账单|对[账帐]|回款|应收|实收|核对)|(?:monthly|month.end|annual|year.end).*(?:billing|reconcil)/i.test(task.title);
}

/** 判定时需要的界面现状 */
export interface GateOptions {
  demoLiveEnabled: boolean;
  hasLiveView: boolean;
}

/** 判定结果 */
export interface GateResult {
  /** 为空表示电脑当前没有任务，按空闲处理 */
  state: TaskState | null;
  taskKey: string;
  /** 是否应把这张卡片显示出来 */
  eligible: boolean;
  /** 连接时的快照只用于建立基线，直接丢弃不刷新界面 */
  suppressed: boolean;
}

/**
 * Bridge 事件的显示判定。集中管理「基线」与「已武装的轮次」，
 * 避免刚连上时把已结束的旧轮次当成新任务弹出。
 */
export class BridgeEventGate {
  private armedKey: string = '';
  private baselineKey: string = '';
  private first: boolean = true;

  /** 开始监听时整体重置 */
  reset(): void {
    this.armedKey = '';
    this.baselineKey = '';
    this.first = true;
  }

  /** 电脑会话结束：只清轮次标识，保留首帧标记 */
  clearKeys(): void {
    this.armedKey = '';
    this.baselineKey = '';
  }

  /** 主动把某一轮标记为可显示（例如进入微信场景时沿用当前任务） */
  arm(key: string): void {
    this.armedKey = key;
  }

  decide(event: TaskEvent, options: GateOptions): GateResult {
    const initial = this.first;
    const snapshot = event.snapshot || (initial && event.type === 'task.update');
    this.first = false;
    const state = taskStateFromEvent(event);
    if (state === null) {
      return { state: null, taskKey: '', eligible: false, suppressed: false };
    }
    const taskKey = taskKeyOf(state);
    // 账单任务结束时的自然语言补充请求，转成待决策问题
    if (isMonthlyBilling(state) && !state.decision && event.billingFollowup?.type === 'billing_reply') {
      state.phase = TaskPhase.PENDING;
      state.decision = event.billingFollowup;
    }
    const canReply = state.phase === TaskPhase.PENDING && !!state.decision?.decisionId;
    if (initial && snapshot && (canReply || isTerminal(state.phase))) {
      this.baselineKey = taskKey;
    }
    // 卡片对所有 CodeBuddy 任务显示；baseline 只用于跳过刚连上时已结束的轮次
    if (!snapshot && taskKey !== this.baselineKey && (canReply || !isTerminal(state.phase))) {
      this.armedKey = taskKey;
    }
    return {
      state: state,
      taskKey: taskKey,
      eligible: this.armedKey === taskKey,
      suppressed: snapshot && !options.demoLiveEnabled && !options.hasLiveView
    };
  }
}
