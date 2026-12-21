/**
 * 任务统一状态模型。
 * 与数据来源无关：后续接入 Mac 侧 wb-live-agent 推送的 JSON 时，反序列化到同一结构即可。
 */

/** 任务阶段（与 WorkBuddy 云端任务 status 枚举对齐） */
export enum TaskPhase {
  /** 正在分析需求并整理执行思路 */
  PLANNING = 'planning',
  /** 正在执行工具调用或生成内容 */
  WORKING = 'working',
  /** 等待用户确认或补充输入 */
  PENDING = 'pending',
  /** 任务已完成 */
  COMPLETED = 'completed',
  /** 执行失败 */
  FAILED = 'failed',
}

/** 阶段对应的中文文案 */
export function phaseLabel(phase: TaskPhase): string {
  switch (phase) {
    case TaskPhase.PLANNING:
      return '规划中';
    case TaskPhase.WORKING:
      return '执行中';
    case TaskPhase.PENDING:
      return '等待确认';
    case TaskPhase.COMPLETED:
      return '已完成';
    case TaskPhase.FAILED:
      return '执行失败';
    default:
      return '未知';
  }
}

/** 是否为终态（终态应结束实况窗） */
export function isTerminal(phase: TaskPhase): boolean {
  return phase === TaskPhase.COMPLETED || phase === TaskPhase.FAILED;
}

/** 步骤进度 */
export interface StepProgress {
  /** 已完成步骤数 */
  done: number;
  /** 总步骤数；为 0 表示任务未拆解步骤，无法计算百分比 */
  total: number;
}

/** 单个任务快照 */
export interface TaskState {
  /** 会话 ID，作为实况窗与事件去重的键 */
  sessionId: string;
  /** 任务标题 */
  title: string;
  /** 当前阶段 */
  phase: TaskPhase;
  /** 当前正在执行的工具名，如 Edit / Bash；无则为空 */
  currentTool: string;
  /** 最近一条可展示的进度描述 */
  detail: string;
  /** 步骤进度 */
  steps: StepProgress;
  /** 最近事件时间（毫秒时间戳） */
  lastEventAt: number;
}

/** 百分比 0-100；total 为 0 时返回 0 */
export function progressPercent(state: TaskState): number {
  if (state.steps.total <= 0) {
    return 0;
  }
  const pct = Math.floor((state.steps.done / state.steps.total) * 100);
  return Math.max(0, Math.min(100, pct));
}

/**
 * 运行中的“体感进度”（不是真实完成度）。
 * agent 的 steps.total 是已发起的工具调用数，会边执行边增长，done/total 恒接近 100%，
 * 不能当完成度用。这里用渐近曲线把已执行步数映射到 5%~90%：
 * 步数越多越接近 90%，但永远不到 100%，避免“未完成却显示完成态”。
 * 终态才由调用方显示 100%。
 */
export function runningPercent(state: TaskState): number {
  const done = Math.max(0, state.steps.done);
  // 90 - 85 / (1 + done / 8)：done=0 → 5%，done=8 → 47%，done=40 → 76%，上限 90%
  const pct = 90 - 85 / (1 + done / 8);
  return Math.max(5, Math.min(90, Math.round(pct)));
}

/** 从 JSON 对象解析 TaskState，字段缺失或非法时返回 null */
export function parseTaskState(raw: Record<string, Object>): TaskState | null {
  if (!raw) {
    return null;
  }
  const sessionId = raw['sessionId'];
  if (typeof sessionId !== 'string' || sessionId.length === 0) {
    return null;
  }
  const phaseRaw = raw['phase'];
  const phase = phaseFromValue(typeof phaseRaw === 'string' ? phaseRaw : '');
  // HTTP 解析出的 JSON 是普通对象； ArkTS 严格模式下需显式断言为 Record 再取字段
  let done = 0;
  let total = 0;
  const stepsRaw = raw['steps'];
  if (typeof stepsRaw === 'object' && stepsRaw !== null) {
    const steps = stepsRaw as Record<string, Object>;
    const d: Object | undefined = steps['done'];
    const t: Object | undefined = steps['total'];
    done = typeof d === 'number' ? d as number : 0;
    total = typeof t === 'number' ? t as number : 0;
  }
  const doneNum = Number(done);
  const totalNum = Number(total);
  return {
    sessionId: sessionId,
    title: typeof raw['title'] === 'string' ? raw['title'] : sessionId,
    phase: phase,
    currentTool: typeof raw['currentTool'] === 'string' ? raw['currentTool'] : '',
    detail: typeof raw['detail'] === 'string' ? raw['detail'] : '',
    steps: {
      done: Number.isFinite(doneNum) ? doneNum : 0,
      total: Number.isFinite(totalNum) ? totalNum : 0,
    },
    lastEventAt: typeof raw['lastEventAt'] === 'number' ? raw['lastEventAt'] : 0,
  } as TaskState;
}

function phaseFromValue(value: string): TaskPhase {
  switch (value) {
    case TaskPhase.PLANNING:
      return TaskPhase.PLANNING;
    case TaskPhase.WORKING:
      return TaskPhase.WORKING;
    case TaskPhase.PENDING:
      return TaskPhase.PENDING;
    case TaskPhase.COMPLETED:
      return TaskPhase.COMPLETED;
    case TaskPhase.FAILED:
      return TaskPhase.FAILED;
    default:
      return TaskPhase.WORKING;
  }
}
