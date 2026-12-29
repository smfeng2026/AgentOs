import { isTerminal, TaskPhase, TaskState } from '../model/TaskState';

export class DemoLiveOverlay {
  private current: TaskState | undefined;
  private dismissed: boolean = false;

  show(task: TaskState, eligible: boolean): boolean {
    // 待决策状态一律上卡片：除月度账单任务外，电脑端的权限确认等决策也在这里让用户选择。
    const hasDecision = task.phase === TaskPhase.PENDING && task.decision !== undefined;
    // 其余非账单任务（继续处理截图、切换到其他 CLI 任务）保留原卡片，等待用户关闭。
    if (!eligible && !hasDecision) return this.settle();
    const previous = this.current;
    const newTurn = !previous || previous.sessionId !== task.sessionId || this.nextTurn(previous, task);
    if (newTurn) this.dismissed = false;
    const decisionId = task.decision?.decisionId;
    const newDecision = !!decisionId && (newTurn || previous?.decision?.decisionId !== decisionId);
    // 新决策需要用户处理：用户此前关掉的卡片重新显示
    if (newDecision) this.dismissed = false;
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
