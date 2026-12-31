import { isTerminal, phaseLabel, TaskPhase, TaskState } from '../../model/TaskState';
import { KIND_DECISION, KIND_DONE, KIND_EVIDENCE, KIND_PROGRESS, LiveTemplate } from './LiveTemplate';

/** 模板映射结果：模板本身，加上回复所需的上下文信息 */
export interface SceneTemplate {
  template: LiveTemplate;
  prompt: string;
  /** 电脑正等着回答（问答或账单补充） */
  ready: boolean;
  /** 任务执行中且已有轮次，可主动补充资料 */
  canSupplement: boolean;
  /** 回传时使用的决策标识；为空表示当前没有可回复的目标 */
  decisionId: string;
}

/**
 * 任务状态 → 实况窗模板。纯函数，不碰窗口、存储与网络，便于单独核对与复用。
 * @param task 任务状态
 * @param settled 本轮是否已结束（含被保留的旧卡片）
 * @param key 本轮标识，用于进度文案去重
 */
export function mapSceneTemplate(task: TaskState, settled: boolean, key: string): SceneTemplate {
  const decision = !settled ? task.decision : undefined;
  const isProgress = !settled && (task.phase === TaskPhase.PLANNING || task.phase === TaskPhase.WORKING);
  const ready = decision?.type === 'choice' || decision?.type === 'billing_reply';
  const canSupplement = isProgress && task.turn !== undefined && task.turn > 0;
  const prompt = decision?.prompt ?? task.title;
  const hasOptions = (decision?.options.length ?? 0) > 0;
  // 完成态（任务已结束，或被保留的旧卡片）与补充资料共用同一套布局，底部保留语音条
  const done = settled;
  const kind = done ? KIND_DONE : hasOptions ? KIND_DECISION :
    isProgress || isTerminal(task.phase) ? KIND_PROGRESS : KIND_EVIDENCE;
  const taskPrompt = task.billingPrompt || task.title;
  // 账单类目标题只用于账单任务；非账单任务（如电脑端的权限确认）用中性标题
  let category = '账单核对';
  if (task.billingTask === false) {
    category = '电脑任务';
  } else if (/全年|年度|今年|20\d{2}\s*年|annual|year.end/i.test(taskPrompt)) {
    category = '全年对账';
  }
  const template: LiveTemplate = {
    kind: kind,
    title: category,
    headline: hasOptions ? prompt : category,
    detail: hasOptions ? decision?.arguments ?? '' : task.title,
    status: hasOptions ? '待选择' : isProgress ? '进行中' :
      done && !isTerminal(task.phase) ? '已结束' : phaseLabel(task.phase),
    done: task.steps.done,
    total: task.steps.total,
    options: decision?.options ?? [],
    voice: canSupplement || ready,
    running: isProgress,
    decisionId: decision?.decisionId ?? '',
    progressKey: kind === KIND_PROGRESS ? key : undefined
  };
  return {
    template: template,
    prompt: prompt,
    ready: ready,
    canSupplement: canSupplement,
    decisionId: ready ? decision?.decisionId ?? '' : canSupplement ? `progress-reply-${task.turn}` : ''
  };
}
