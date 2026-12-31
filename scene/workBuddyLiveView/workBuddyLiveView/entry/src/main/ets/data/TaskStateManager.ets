import { TaskState, TaskPhase, StepProgress, Decision, DecisionOption } from '../model/TaskState';

/** Bridge 推送的任务事件：task.discovered / task.update / task.ended */
export interface TaskEvent {
  /** task.discovered（发现会话）/ task.update（状态变化）/ task.ended（会话结束） */
  type: string;
  /** 会话 ID，作为实况窗与去重的键 */
  sessionId: string;
  turn?: number;
  snapshot?: boolean;
  project: string;
  title: string;
  billingTask?: boolean;
  billingPrompt?: string;
  /** started / thinking / working / waiting / ended */
  status: string;
  /** 阶段标识，如 analysis、editing、permission、turn_done */
  stage: string;
  stageName: string;
  /** 最近一条可展示的进度描述 */
  detail: string;
  currentTool: string;
  steps: StepProgress;
  /** 待处理的权限请求；仅 waiting/permission 且 Bridge 拿到内容时有值 */
  decision?: Decision;
  billingFollowup?: Decision;
  /** 一轮结束的原因：end_turn / cancelled / error；执行中没有 */
  outcome: string;
  /** 最近事件时间（毫秒时间戳） */
  updatedAt: number;
}

function asRecord(value: Object | undefined | null): Record<string, Object> | null {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return null;
  }
  return value as Record<string, Object>;
}

function str(rec: Record<string, Object> | null, key: string): string {
  if (rec === null) {
    return '';
  }
  const value = rec[key];
  return typeof value === 'string' ? value as string : '';
}

/** 解析 Bridge 推送的 decision（权限请求）；缺失或无有效选项时返回 undefined */
function parseDecision(raw: Object | undefined): Decision | undefined {
  const rec = asRecord(raw);
  if (rec === null) {
    return undefined;
  }
  const prompt = str(rec, 'prompt');
  const rawOptions = rec['options'];
  if (prompt.length === 0 || !Array.isArray(rawOptions)) {
    return undefined;
  }
  const options: DecisionOption[] = [];
  const arr = rawOptions as Object[];
  for (let i = 0; i < arr.length; i++) {
    const opt = asRecord(arr[i]);
    const label = str(opt, 'label');
    if (opt !== null && label.length > 0) {
      options.push({
        label: label,
        description: str(opt, 'description'),
        action: str(opt, 'id').length > 0 ? str(opt, 'id') : label,
      });
    }
  }
  if (options.length === 0 && str(rec, 'type') !== 'billing_reply') {
    return undefined;
  }
  const decision: Decision = {
    decisionId: str(rec, 'decisionId'),
    type: str(rec, 'type'),
    prompt: prompt,
    risk: str(rec, 'risk'),
    arguments: str(rec, 'arguments'),
    options: options,
  };
  return decision;
}

/** Bridge 对手机决定的处理结果 */
export interface DecisionResult {
  decisionId?: string;
  ok: boolean;
  message: string;
}

/** 解析 Bridge 返回的 decision.result；格式不符时返回 null */
export function parseDecisionResult(text: string): DecisionResult | null {
  let raw: Record<string, Object> | null = null;
  try {
    raw = asRecord(JSON.parse(text) as Object);
  } catch (err) {
    return null;
  }
  if (raw === null || str(raw, 'type') !== 'decision.result') {
    return null;
  }
  return { decisionId: str(raw, 'decisionId'), ok: raw['ok'] === true, message: str(raw, 'message') };
}

/** 解析一条 Bridge 事件；格式不符时返回 null */
export function parseTaskEvent(text: string): TaskEvent | null {
  let raw: Record<string, Object> | null = null;
  try {
    raw = asRecord(JSON.parse(text) as Object);
  } catch (err) {
    return null;
  }
  if (raw === null) {
    return null;
  }
  const type = str(raw, 'type');
  const sessionId = str(raw, 'sessionId');
  if ((type !== 'task.discovered' && type !== 'task.update' && type !== 'task.ended') || sessionId.length === 0) {
    return null;
  }
  let done = 0;
  let total = 0;
  const steps = asRecord(raw['steps']);
  if (steps !== null) {
    done = typeof steps['done'] === 'number' ? steps['done'] as number : 0;
    total = typeof steps['total'] === 'number' ? steps['total'] as number : 0;
  }
  const stepProgress: StepProgress = { done: done, total: total };
  const event: TaskEvent = {
    type: type,
    sessionId: sessionId,
    turn: typeof raw['turn'] === 'number' ? raw['turn'] as number : undefined,
    snapshot: raw['snapshot'] === true,
    project: str(raw, 'project'),
    title: str(raw, 'title'),
    billingTask: typeof raw['billingTask'] === 'boolean' ? raw['billingTask'] as boolean : undefined,
    billingPrompt: str(raw, 'billingPrompt'),
    status: str(raw, 'status'),
    stage: str(raw, 'stage'),
    stageName: str(raw, 'stageName'),
    detail: str(raw, 'detail'),
    currentTool: str(raw, 'currentTool'),
    steps: stepProgress,
    decision: parseDecision(raw['decision']),
    billingFollowup: parseDecision(raw['billingFollowup']),
    outcome: str(raw, 'outcome'),
    updatedAt: typeof raw['updatedAt'] === 'number' ? raw['updatedAt'] as number : 0,
  };
  return event;
}

/**
 * 把 Bridge 事件转换成页面使用的任务状态（界面与实况窗共用同一个模型）。
 * 还没有任务（started）或会话已结束（ended）时返回 null，由调用方按「空闲」处理。
 */
export function taskStateFromEvent(event: TaskEvent): TaskState | null {
  let phase: TaskPhase = TaskPhase.WORKING;
  let hasTask: boolean = true;
  if (event.status === 'thinking') {
    phase = TaskPhase.PLANNING;
  } else if (event.status === 'working') {
    phase = TaskPhase.WORKING;
  } else if (event.status === 'waiting') {
    if (event.stage === 'permission') {
      phase = TaskPhase.PENDING;
    } else {
      // 正常结束显示完成；被中断或出错显示失败
      phase = (event.outcome.length === 0 || event.outcome === 'end_turn') ? TaskPhase.COMPLETED : TaskPhase.FAILED;
    }
  } else {
    hasTask = false;
  }
  if (!hasTask) {
    return null;
  }
  const steps: StepProgress = { done: event.steps.done, total: event.steps.total };
  const state: TaskState = {
    sessionId: event.sessionId,
    turn: event.turn,
    title: event.title,
    billingTask: event.billingTask,
    billingPrompt: event.billingPrompt,
    phase: phase,
    currentTool: event.currentTool,
    detail: event.detail,
    steps: steps,
    lastEventAt: event.updatedAt,
    decision: event.stage === 'permission' ? event.decision : undefined,
  };
  return state;
}
