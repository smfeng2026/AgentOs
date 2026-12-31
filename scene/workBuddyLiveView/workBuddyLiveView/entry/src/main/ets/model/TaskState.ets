/**
 * 任务统一状态模型。
 * 与数据来源无关：电脑侧 Bridge 推送的事件经 TaskStateManager 转成同一结构。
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

/** 决策选项 */
export interface DecisionOption {
  /** 选项文案，如「批准并继续」 */
  label: string;
  /** 选项说明 */
  description: string;
  /** 语义动作，如 approve / reject */
  action: string;
}

/** 待决策信息（pending 时由 Bridge 从权限请求中提取） */
export interface Decision {
  /** 决策唯一 ID，用于幂等提交 */
  decisionId: string;
  /** approve_reject（工具授权）/ choice（AskUserQuestion 问答） */
  type: string;
  /** 问题文案 */
  prompt: string;
  /** 风险等级：低 / 中 / 高 */
  risk: string;
  /** 操作摘要，如命令说明或文件路径；问答类为空 */
  arguments: string;
  /** 可选项 */
  options: DecisionOption[];
}

/** 单个任务快照 */
export interface TaskState {
  /** 会话 ID，作为实况窗与事件去重的键 */
  sessionId: string;
  /** 同一 CodeBuddy 会话里，当前是第几轮任务。旧来源可能没有该字段。 */
  turn?: number;
  /** 任务标题 */
  title: string;
  /** Bridge 根据完整任务请求判断是否属于对账场景。 */
  billingTask?: boolean;
  billingPrompt?: string;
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
  /** 待决策信息；仅 pending 且需要用户选择时存在 */
  decision?: Decision;
}

/** 本轮任务标识：会话 + 轮次（无轮次时退回标题）。判定与模板映射共用同一口径 */
export function taskKeyOf(state: TaskState): string {
  return `${state.sessionId}:${state.turn ?? state.title}`;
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
    decision: parseDecision(raw['decision']),
  } as TaskState;
}

/** 从 JSON 解析决策信息；缺失或无问题时返回 undefined */
function parseDecision(raw: Object | undefined): Decision | undefined {
  if (typeof raw !== 'object' || raw === null) {
    return undefined;
  }
  const d = raw as Record<string, Object>;
  const prompt = typeof d['prompt'] === 'string' ? d['prompt'] as string : '';
  if (prompt.length === 0) {
    return undefined;
  }
  const options: DecisionOption[] = [];
  const optsRaw = d['options'];
  if (Array.isArray(optsRaw)) {
    const arr = optsRaw as Object[];
    for (let i = 0; i < arr.length; i++) {
      const o = arr[i];
      if (typeof o === 'object' && o !== null) {
        const od = o as Record<string, Object>;
        const label = typeof od['label'] === 'string' ? od['label'] as string : '';
        if (label.length > 0) {
          options.push({
            label: label,
            description: typeof od['description'] === 'string' ? od['description'] as string : '',
            action: typeof od['action'] === 'string' ? od['action'] as string : label,
          });
        }
      }
    }
  }
  return {
    decisionId: typeof d['decisionId'] === 'string' ? d['decisionId'] as string : '',
    type: typeof d['type'] === 'string' ? d['type'] as string : 'choice',
    prompt: prompt,
    risk: typeof d['risk'] === 'string' ? d['risk'] as string : '中',
    arguments: typeof d['arguments'] === 'string' ? d['arguments'] as string : '',
    options: options,
  };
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
