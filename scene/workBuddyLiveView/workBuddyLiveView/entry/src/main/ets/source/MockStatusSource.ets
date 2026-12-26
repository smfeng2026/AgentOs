import { TaskPhase, TaskState, Decision } from '../model/TaskState';

/** 单个模拟事件 */
interface MockEvent {
  phase: TaskPhase;
  currentTool: string;
  detail: string;
  /** 本次事件后步骤进度的增量 */
  doneDelta: number;
  /** 距上一事件的间隔（毫秒） */
  delayMs: number;
  /** 待决策信息（pending 事件可选） */
  decision?: Decision;
}

/**
 * 模拟状态源：按脚本定时推进一个虚构任务，用于不依赖 Mac 侧服务验证实况窗。
 * 接入真实数据后，由 MacConnectionService 替换。
 */
export class MockStatusSource {
  private readonly callback: (state: TaskState) => void;
  private timerId: number = -1;
  private running: boolean = false;
  private index: number = 0;
  private done: number = 0;
  private readonly total: number = 5;

  constructor(callback: (state: TaskState) => void) {
    this.callback = callback;
  }

  private readonly script: MockEvent[] = [
    { phase: TaskPhase.PLANNING, currentTool: '', detail: '正在阅读需求并拆解步骤', doneDelta: 0, delayMs: 200 },
    { phase: TaskPhase.WORKING, currentTool: 'Read', detail: '读取 test/test.md', doneDelta: 0, delayMs: 2500 },
    { phase: TaskPhase.WORKING, currentTool: 'Bash', detail: '探测 Open API 端点连通性', doneDelta: 1, delayMs: 3000 },
    { phase: TaskPhase.WORKING, currentTool: 'Write', detail: '编写 Mock 测试服务', doneDelta: 1, delayMs: 3000 },
    {
      phase: TaskPhase.PENDING, currentTool: 'AskUserQuestion', detail: '等待确认：是否继续执行真实授权测试？', doneDelta: 0, delayMs: 3500,
      decision: {
        decisionId: 'mock-decision-script', type: 'approve_reject',
        prompt: '是否继续执行真实授权测试？将访问线上端点并消耗少量配额。', risk: '中',
        arguments: 'curl -sS https://example.com/openapi/v2/localassistant/online',
        // 实况窗选项按钮由系统渲染：等宽、单行、超长省略，文案建议 ≤4 字
        options: [
          { label: '批准', description: '继续执行真实授权测试', action: 'approve' },
          { label: '拒绝', description: '停止本次测试', action: 'reject' },
        ],
      },
    },
    { phase: TaskPhase.WORKING, currentTool: 'Bash', detail: '运行 Mock 端到端测试', doneDelta: 1, delayMs: 4000 },
    { phase: TaskPhase.WORKING, currentTool: 'Edit', detail: '修补探针脚本并回归', doneDelta: 1, delayMs: 3000 },
    { phase: TaskPhase.WORKING, currentTool: 'present_files', detail: '整理测试报告', doneDelta: 1, delayMs: 3000 },
    { phase: TaskPhase.COMPLETED, currentTool: '', detail: '任务完成，报告已生成', doneDelta: 0, delayMs: 2500 },
  ];

  isRunning(): boolean {
    return this.running;
  }

  start(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.index = 0;
    this.done = 0;
    this.scheduleNext();
  }

  stop(): void {
    this.running = false;
    if (this.timerId !== -1) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
  }

  private scheduleNext(): void {
    if (this.index >= this.script.length) {
      this.running = false;
      return;
    }
    const event = this.script[this.index];
    this.timerId = setTimeout(() => {
      if (!this.running) {
        return;
      }
      this.done = Math.min(this.total, this.done + event.doneDelta);
      const state: TaskState = {
        sessionId: 'mock-session-001',
        title: '参考 test.md 说明执行测试',
        phase: event.phase,
        currentTool: event.currentTool,
        detail: event.detail,
        steps: { done: this.done, total: this.total },
        lastEventAt: Date.now(),
        decision: event.decision,
      };
      this.callback(state);
      this.index++;
      this.scheduleNext();
    }, event.delayMs);
  }
}
