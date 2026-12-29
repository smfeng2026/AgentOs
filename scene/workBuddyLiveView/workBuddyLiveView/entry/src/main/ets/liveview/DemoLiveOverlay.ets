import { isTerminal, TaskState } from '../model/TaskState';

export class DemoLiveOverlay {
  private current: TaskState | undefined;
  private dismissed: boolean = false;

  show(task: TaskState, eligible: boolean): boolean {
    // 继续处理截图或切换到其他 CLI 任务时，保留原账单卡片，等待用户关闭。
    if (!eligible) return this.settle();
    const previous = this.current;
    const newTurn = !previous || previous.sessionId !== task.sessionId || this.nextTurn(previous, task);
    if (newTurn) this.dismissed = false;
    const decisionId = task.decision?.decisionId;
    const newDecision = !!decisionId && (newTurn || previous?.decision?.decisionId !== decisionId);
    if (!newTurn && newDecision) {
      AppStorage.setOrCreate('wbDemoLiveReceiptKey', '');
    }
    this.current = task;
    const wasVisible = AppStorage.get<boolean>('wbDemoLiveVisible') === true;
    const visible = !this.dismissed;
    if (visible && (newTurn || !wasVisible || newDecision)) {
      AppStorage.setOrCreate('wbDemoLiveExpanded', newDecision);
    }
    if (!visible) AppStorage.setOrCreate('wbDemoLiveVisible', false);
    AppStorage.setOrCreate('wbDemoLiveSettled', isTerminal(task.phase));
    AppStorage.setOrCreate('wbDemoLiveTask', visible ? task : null);
    AppStorage.setOrCreate('wbDemoLiveVisible', visible);
    return visible;
  }

  settle(): boolean {
    const visible = AppStorage.get<boolean>('wbDemoLiveVisible') === true;
    if (visible) AppStorage.setOrCreate('wbDemoLiveSettled', true);
    return visible;
  }

  isDismissed(): boolean {
    return this.dismissed;
  }

  private nextTurn(previous: TaskState, task: TaskState): boolean {
    if (previous.turn !== undefined && task.turn !== undefined) {
      return task.turn > previous.turn;
    }
    return isTerminal(previous.phase) && !isTerminal(task.phase);
  }

  dismiss(): void {
    this.dismissed = true;
    AppStorage.setOrCreate('wbDemoLiveVisible', false);
    AppStorage.setOrCreate('wbDemoLiveTask', null);
  }

  clear(): void {
    this.current = undefined;
    this.dismissed = false;
    AppStorage.setOrCreate('wbDemoLiveVisible', false);
    AppStorage.setOrCreate('wbDemoLiveSettled', false);
    AppStorage.setOrCreate('wbDemoLiveTask', null);
    AppStorage.setOrCreate('wbDemoLiveExpanded', false);
    AppStorage.setOrCreate('wbDemoLiveReceiptKey', '');
  }
}
