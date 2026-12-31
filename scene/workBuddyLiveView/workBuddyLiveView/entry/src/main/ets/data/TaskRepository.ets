import { TaskState } from '../model/TaskState';

/**
 * 任务状态缓存。
 * 实时推送送来的状态先经过这里，
 * 内容相同的状态只向外发布一次，避免实况窗和事件日志被重复刷新。
 */
export class TaskRepository {
  private current: TaskState | undefined = undefined;

  /** 当前缓存的状态；没有任务时为 undefined */
  latest(): TaskState | undefined {
    return this.current;
  }

  /** 收到一条状态；内容有变化时更新缓存并返回 true */
  accept(state: TaskState): boolean {
    const last = this.current;
    // 乱序保护：Bridge 会重放/乱序推送旧快照（updatedAt 倒退），
    // 旧快照会把刚发布的决策态/完成态刷回进度态，必须丢弃
    if (last !== undefined && state.lastEventAt < last.lastEventAt) {
      return false;
    }
    if (last !== undefined && this.isSame(last, state)) {
      return false;
    }
    this.current = state;
    return true;
  }

  /** 电脑报告空闲（没有任务或会话已结束）时清空缓存 */
  clear(): void {
    this.current = undefined;
  }

  /** 是否为同一状态：会话、阶段、描述、工具、步骤、待处理请求都相同 */
  private isSame(a: TaskState, b: TaskState): boolean {
    return a.sessionId === b.sessionId
      && a.turn === b.turn
      && a.billingTask === b.billingTask
      && a.billingPrompt === b.billingPrompt
      && a.phase === b.phase
      && a.detail === b.detail
      && a.currentTool === b.currentTool
      && a.steps.done === b.steps.done
      && a.steps.total === b.steps.total
      && (a.decision?.decisionId ?? '') === (b.decision?.decisionId ?? '');
  }
}
