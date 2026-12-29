import { TaskPhase, TaskState, Decision, DecisionOption, isTerminal, phaseLabel, runningPercent } from '../model/TaskState';
import { MockStatusSource } from '../source/MockStatusSource';
import { BackgroundKeepAlive } from '../source/BackgroundKeepAlive';
import { MacConnectionService } from '../source/MacConnectionService';
import { TaskEvent, DecisionResult, taskStateFromEvent } from '../source/TaskStateManager';
import { TaskRepository } from '../source/TaskRepository';
import { UiPreviewPanel } from '../components/UiPreviewPanel';
import { WbLiveCard } from '../liveview/WbLiveCard';
import { DemoLiveOverlay } from '../liveview/DemoLiveOverlay';
import { EVIDENCE_ACTION, isUsbBridge, WechatEvidenceContext } from '../source/WechatEvidence';
import { common } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';

const DOMAIN = 0x0001;
const TAG = 'WbIndex';
/** 专业黑白灰主色：近黑主色 / 次级文字 / 未选中浅灰底 / 描边 */
const INK = '#FF2B2B2E';
const INK_SOFT = '#FF5F5E5A';
const PAPER = '#FFF2F2F3';
const LINE = '#FFE3E3E4';
const PREFS_NAME = 'wb_liveview';
const PREF_KEY_URL = 'agent_url';
/**
 * 电脑侧 Bridge（agent/start-agent.sh）的地址。仓库不预置，首次使用在输入框填写后记住：
 *  1. USB：执行过 hdc rport tcp:8787 tcp:8787 时填 http://127.0.0.1:8787
 *  2. 局域网：电脑与手机连同一 Wi-Fi，填 http://<电脑局域网 IP>:8787
 */
const DEFAULT_AGENT_URL = '';

/** 阶段对应的主题色 */
function phaseColor(phase: TaskPhase): string {
  switch (phase) {
    case TaskPhase.PLANNING:
      return '#FF854F0B';
    case TaskPhase.WORKING:
      return '#FF185FA5';
    case TaskPhase.PENDING:
      return '#FFBA7517';
    case TaskPhase.COMPLETED:
      return '#FF3B6D11';
    case TaskPhase.FAILED:
      return '#FFA32D2D';
    default:
      return '#FF5F5E5A';
  }
}

/** 数据来源模式 */
enum SourceMode {
  MOCK = 'mock',
  /** 经电脑侧 Bridge 同步终端里 CodeBuddy 的任务进度 */
  REAL = 'real',
  /** 本地 UI 预览：调试进度 / 决策 / 完成三种卡片样式，不连接电脑 */
  PREVIEW = 'preview',
}

/** 决策卡选项的配色 */
interface OptionStyle {
  background: string;
  border: string;
  font: string;
}

@Entry
@Component
struct Index {
  @State taskTitle: string = '尚未开始';
  @State phase: TaskPhase = TaskPhase.WORKING;
  @State phaseText: string = '空闲';
  @State hasTask: boolean = false;
  @State currentTool: string = '';
  @State detail: string = '选择数据来源后开始，实况窗会跟随任务进度实时更新';
  @State done: number = 0;
  @State total: number = 0;
  @State percent: number = 0;
  @State liveViewEnabled: boolean = false;
  @State demoLiveEnabled: boolean = false;
  @State liveViewStatus: string = '检查中…';
  @State running: boolean = false;
  @State hasLiveView: boolean = false;
  @State eventLog: string[] = [];
  @State mode: SourceMode = SourceMode.REAL;
  @State agentUrl: string = DEFAULT_AGENT_URL;
  @State notificationGranted: boolean = false;
  @State sourceStatus: string = '';
  @State decision: Decision | undefined = undefined;
  @State decisionFeedback: string = '';
  /** 是否正在等待电脑处理这次选择 */
  @State decisionPending: boolean = false;
  /** 最近一次选择是否被电脑接受 */
  @State decisionOk: boolean = false;
  /** 统一实况窗直发器：同一通知承载进度/决策/完成三模式，按 layoutType 切换模板 */
  private liveCard: WbLiveCard | undefined = undefined;
  private systemPublication: Promise<void> = Promise.resolve();
  private demoLive: DemoLiveOverlay = new DemoLiveOverlay();
  private demoBillingKey: string = '';
  private demoChoiceId: string = '';
  private demoBaselineKey: string = '';
  private firstBridgeEvent: boolean = true;
  private mockSource: MockStatusSource | undefined = undefined;
  /** 与电脑侧 Bridge 的实时连接 */
  private macConnection: MacConnectionService | undefined = undefined;
  private bridgeSessionId: string = '';
  /** 状态缓存：内容相同的状态只刷新一次 */
  private taskRepo: TaskRepository = new TaskRepository();
  private keepAlive: BackgroundKeepAlive | undefined = undefined;
  @State keepAliveStatus: string = '';
  private context: common.UIAbilityContext | undefined = undefined;
  /** 实况窗决策卡按钮选中的选项（由 EntryAbility 写入） */
  @StorageLink('wbDecisionAction') @Watch('onCardDecision') cardDecision: string = '';
  /** 选中选项的文案（与 wbDecisionAction 一起由 EntryAbility 写入） */
  @StorageLink('wbDecisionLabel') cardDecisionLabel: string = '';
  @StorageLink('wbDemoChoiceRequest') @Watch('onDemoChoice') demoChoiceRequest: string = '';
  @StorageLink('wbDemoDismissRequest') @Watch('dismissDemoLive') demoDismissRequest: number = 0;

  async aboutToAppear(): Promise<void> {
    this.context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.liveCard = new WbLiveCard(this.context);
    this.keepAlive = new BackgroundKeepAlive(this.context, this.context.abilityInfo.bundleName,
      this.context.abilityInfo.name);
    this.mockSource = new MockStatusSource((state: TaskState) => {
      this.onTaskState(state);
    });
    this.liveViewEnabled = await this.liveCard.isEnabled();
    this.liveViewStatus = this.liveViewEnabled
      ? '实况窗已开启'
      : '实况窗开关未打开（设置 > 通知和状态栏 > 实况窗）';
    await this.ensureNotificationPermission();
    await this.loadSavedUrl();
  }

  /** 读取上次使用的 agent 地址 */
  private async loadSavedUrl(): Promise<void> {
    if (!this.context) {
      return;
    }
    try {
      const store = await preferences.getPreferences(this.context, PREFS_NAME);
      const saved = await store.get(PREF_KEY_URL, '') as string;
      await store.flush();
      // 历史版本可能存下拼接的脏地址（多段 http），遇到则回退到预置地址
      if (typeof saved === 'string' && saved.length > 0) {
        const segs = saved.match(/https?:\/\//g);
        if (segs === null || segs.length <= 1) {
          this.agentUrl = saved;
        }
      }
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'load url failed: %{public}s', JSON.stringify(err));
    }
  }

  /** 记住本次使用的 agent 地址 */
  private async saveUrl(url: string): Promise<void> {
    if (!this.context) {
      return;
    }
    try {
      const store = await preferences.getPreferences(this.context, PREFS_NAME);
      await store.put(PREF_KEY_URL, url);
      await store.flush();
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'save url failed: %{public}s', JSON.stringify(err));
    }
  }

  aboutToDisappear(): void {
    this.demoLive?.clear();
    this.keepAlive?.stop();
    // 只停止数据源；实况窗保留，由终态或用户手动结束
    this.mockSource?.stop();
    this.macConnection?.stop();
  }

  /**
   * 申请通知权限。实况窗依赖通知能力，开关关闭时 startLiveView 会失败。
   * 已授权时静默跳过；用户拒绝后系统不再弹窗，需要引导去设置里手动打开。
   */
  private async ensureNotificationPermission(): Promise<void> {
    if (!this.context) {
      return;
    }
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (enabled) {
        this.notificationGranted = true;
        return;
      }
      await notificationManager.requestEnableNotification(this.context);
      this.notificationGranted = true;
    } catch (err) {
      const e = err as BusinessError;
      // 1600004：用户拒绝授权
      this.notificationGranted = false;
      hilog.warn(DOMAIN, TAG, 'notification permission: %{public}d %{public}s', e.code, e.message);
    }
  }

  /** 当前是否已到终态 */
  private isTerminalPhase(): boolean {
    return this.phase === TaskPhase.COMPLETED || this.phase === TaskPhase.FAILED;
  }

  private async onTaskState(state: TaskState, showBillingDemo: boolean = false): Promise<void> {
    if (this.decision?.decisionId !== state.decision?.decisionId) {
      this.decisionFeedback = '';
      this.decisionPending = false;
    }
    this.taskTitle = state.title;
    this.phase = state.phase;
    this.phaseText = phaseLabel(state.phase);
    this.hasTask = true;
    this.currentTool = state.currentTool;
    this.detail = state.detail;
    this.done = state.steps.done;
    this.total = state.steps.total;
    // 运行中用渐近曲线（不到 100%），终态固定 100%（与实况窗一致）
    this.percent = isTerminal(state.phase) ? 100 : runningPercent(state);
    this.decision = state.decision;
    if (state.decision === undefined) {
      this.decisionFeedback = '';
      this.decisionPending = false;
    }

    const log = this.eventLog.slice(Math.max(0, this.eventLog.length - 5));
    log.push(`${new Date().toLocaleTimeString()}  ${this.phaseText}  ${state.detail}`);
    this.eventLog = log;

    // 统一实况窗：同一通知按状态切换模板（进度 PROGRESS=3 / 决策 DECISION=101 / 终态 100%）
    // 指纹去重由 WbLiveCard 内部处理，重复推送不会重发通知
    if (this.demoLiveEnabled) {
      this.hasLiveView = this.demoLive.show(state, showBillingDemo);
      // 非账单任务带待处理决策（如电脑端的权限确认）时，自绘卡片同样切到决策态
      const waitingDecision = state.phase === TaskPhase.PENDING && state.decision !== undefined;
      this.liveViewStatus = this.hasLiveView ?
        (waitingDecision ? '微信场景实况窗：待你决策' : '微信场景有账单实况窗') :
        (this.demoLive.isDismissed() ? '本轮实况窗已隐藏，继续监听' : '应用内自绘 · 等待月度账单任务');
    } else {
      this.publishLiveCard(state);
    }

    if (isTerminal(state.phase) && this.mode === SourceMode.MOCK) {
      // 终态：实况窗保留完成态；模拟脚本已播完，真实模式继续等待新任务
      this.running = false;
    }
  }

  private dismissDemoLive(): void {
    if (this.demoLiveEnabled) {
      this.demoLive?.dismiss();
      this.hasLiveView = false;
      this.liveViewStatus = '本轮实况窗已隐藏，继续监听';
    }
  }

  private setDemoLiveEnabled(enabled: boolean): void {
    this.demoLiveEnabled = enabled;
    AppStorage.setOrCreate('wbDemoLiveEnabled', enabled);
    if (enabled) {
      this.closeSystemLiveCard(true);
      this.liveViewStatus = '应用内自绘 · 等待月度账单任务';
    } else {
      this.demoLive?.clear();
      this.liveViewStatus = this.liveViewEnabled ? '实况窗已开启' : '系统实况窗开关未打开';
    }
    this.hasLiveView = false;
  }

  /** 发布统一实况窗，发布结果显示在实况窗状态行 */
  private publishLiveCard(state: TaskState): void {
    this.systemPublication = this.systemPublication.then(async () => {
      if (this.demoLiveEnabled) return;
      await this.liveCard?.publish(state);
      if (this.demoLiveEnabled) return;
      this.hasLiveView = true;
      const mode = state.phase === TaskPhase.PENDING && state.decision !== undefined
        ? '决策（DECISION 模板）'
        : (isTerminal(state.phase) ? '完成态（PROGRESS 100%）' : '进度（PROGRESS 模板）');
      this.liveViewStatus = `实况窗：已发布 · ${mode}`;
    }).catch(() => {
      if (!this.demoLiveEnabled) {
        this.liveViewStatus =
          `实况窗未生效：${this.liveCard?.lastErrorMessage() || '发布失败，检查应用是否具备实况通知权限'}`;
      }
    });
  }

  private closeSystemLiveCard(force: boolean = false): Promise<void> {
    this.systemPublication = this.systemPublication.then(async () => { await this.liveCard?.close(force); });
    return this.systemPublication;
  }

  /** 自绘卡片的关闭由用户控制，系统实况窗仍按原流程处理。 */
  private async onAgentIdle(): Promise<void> {
    this.bridgeSessionId = '';
    this.demoBillingKey = '';
    this.demoBaselineKey = '';
    if (!this.demoLiveEnabled && this.isTerminalPhase()) {
      this.liveViewStatus = '实况窗：已完成，等待新任务';
      return;
    }
    if (this.demoLiveEnabled) {
      this.hasLiveView = this.demoLive.settle();
    } else {
      await this.closeSystemLiveCard();
      this.hasLiveView = false;
    }
    this.liveViewStatus = this.hasLiveView ? '电脑会话已结束，微信实况窗已保留' : '实况窗：等待任务';
    this.phaseText = '空闲';
  }

  private async start(): Promise<void> {
    if (this.running) {
      return;
    }
    this.running = true;
    this.eventLog = [];
    this.demoBillingKey = '';
    this.demoBaselineKey = '';
    this.firstBridgeEvent = true;
    if (this.demoLiveEnabled) {
      this.demoLive?.clear();
      this.hasLiveView = false;
      this.liveViewStatus = '应用内自绘 · 等待月度账单任务';
      await this.closeSystemLiveCard(true);
    }
    if (this.mode === SourceMode.MOCK) {
      this.sourceStatus = '模拟数据';
      this.mockSource?.start();
      return;
    }
    const url = this.agentUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      this.sourceStatus = '请先填写电脑地址（USB 填 http://127.0.0.1:8787，局域网填 http://<电脑IP>:8787）';
      this.running = false;
      return;
    }
    // 必须在前台申请长时任务，退到后台后无法补申请
    const ok = await this.keepAlive?.start();
    if (ok === false) {
      this.sourceStatus = `后台保活申请失败：${this.keepAlive?.lastErrorMessage() || '未知错误'}`;
      this.running = false;
      return;
    }
    this.keepAliveStatus = '后台保活：已开启';
    this.saveUrl(url);
    this.taskRepo = new TaskRepository();
    // Bridge 一有变化就推送过来；断线时自动重连
    this.macConnection?.stop();
    this.macConnection = new MacConnectionService(url, '', (event: TaskEvent) => {
      this.onBridgeEvent(event);
    }, (connected: boolean, message: string) => {
      this.sourceStatus = connected ? '已连接电脑' : `连接中断：${message}，正在重试`;
    });
    this.macConnection.setDecisionResultHandler((result: DecisionResult) => {
      this.onDecisionResult(result);
    });
    this.macConnection.start();
    this.sourceStatus = `正在连接 ${url}`;
  }

  /** 实时推送送来的状态先经缓存去重，再刷新界面与实况窗 */
  private acceptState(state: TaskState, showBillingDemo: boolean): void {
    if (this.taskRepo.accept(state)) {
      this.onTaskState(state, showBillingDemo);
    }
  }

  /** 收到 Bridge 推送的事件：有任务时刷新状态，没有任务或会话结束时按空闲处理 */
  private onBridgeEvent(event: TaskEvent): void {
    const initial = this.firstBridgeEvent;
    const snapshot = event.snapshot || (initial && event.type === 'task.update');
    this.firstBridgeEvent = false;
    const state = taskStateFromEvent(event);
    if (state === null) {
      this.taskRepo.clear();
      this.onAgentIdle();
      return;
    }
    this.bridgeSessionId = event.sessionId;
    const monthlyBilling = this.isMonthlyBilling(state);
    const taskKey = `${state.sessionId}:${state.turn ?? state.title}`;
    if (this.demoLiveEnabled && monthlyBilling && !state.decision && event.billingFollowup?.type === 'billing_reply') {
      state.phase = TaskPhase.PENDING;
      state.decision = event.billingFollowup;
    }
    const canReply = monthlyBilling && state.phase === TaskPhase.PENDING && !!state.decision?.decisionId;
    if (initial && snapshot && (canReply || isTerminal(state.phase))) this.demoBaselineKey = taskKey;
    if (this.demoLiveEnabled && monthlyBilling && !snapshot && taskKey !== this.demoBaselineKey &&
        (canReply || !isTerminal(state.phase))) {
      this.demoBillingKey = taskKey;
    }
    this.acceptState(state, this.demoLiveEnabled && monthlyBilling && this.demoBillingKey === taskKey);
  }

  private async stop(): Promise<void> {
    this.bridgeSessionId = '';
    await this.keepAlive?.stop();
    this.keepAliveStatus = '';
    this.mockSource?.stop();
    this.macConnection?.stop();
    this.macConnection = undefined;
    this.running = false;
    this.demoLive?.clear();
    await this.closeSystemLiveCard();
    this.hasLiveView = false;
    this.phaseText = '已停止';
    this.liveViewStatus = '实况窗：已结束';
    this.sourceStatus = '';
  }

  /** 注入一个模拟待决策状态，用于查看决策模板 UI（不依赖电脑侧任务） */
  private mockDecision(): void {
    const state: TaskState = {
      sessionId: 'mock-decision-001',
      title: '优化登录模块',
      phase: TaskPhase.PENDING,
      currentTool: 'AskUserQuestion',
      detail: '等待确认',
      steps: { done: 3, total: 5 },
      lastEventAt: Date.now(),
      decision: {
        decisionId: 'decision_mock_001',
        type: 'approve_reject',
        prompt: '是否批准修改登录模块？WorkBuddy 准备修改 AuthService.ts 和 TokenManager.ts。',
        risk: '中',
        arguments: 'Edit AuthService.ts',
        // 实况窗选项按钮由系统渲染在卡片底部：等宽、单行、超长省略，文案建议 ≤4 字
        options: [
          { label: '批准', description: '继续执行本次修改', action: 'approve' },
          { label: '拒绝', description: '停止本次修改', action: 'reject' },
        ],
      },
    };
    // 只刷新页面状态；实况窗统一走 onTaskState（决策态自动切 DECISION 模板）
    this.onTaskState(state);
  }

  /** 点击选项：把选择发给电脑，由电脑上的 CodeBuddy 继续执行 */
  private chooseOption(opt: DecisionOption): void {
    this.submitDecision(opt.action, opt.label);
  }

  /**
   * 把一次选择发给电脑。App 内的选项按钮与实况窗卡片上的按钮共用这条路径，
   * 电脑的处理结果由 onDecisionResult 回填到界面反馈。
   * @param action 选项标识（approve/reject/allow/deny…），原样发给电脑
   * @param label 选项文案，仅用于界面反馈
   */
  private submitDecision(action: string, label: string): void {
    const decision = this.decision;
    if (decision === undefined || this.decisionPending) {
      return;
    }
    hilog.info(DOMAIN, TAG, 'decision submit: %{public}s', action);
    if (this.mode === SourceMode.MOCK) {
      this.decisionFeedback = `已选择「${label}」（模拟数据不会发到电脑）`;
      return;
    }
    const sent = this.macConnection?.sendDecision(decision.decisionId, action);
    if (sent !== true) {
      this.decisionFeedback = `已选择「${label}」，但还没有连接电脑，请先点「开始监听」`;
      return;
    }
    this.decisionPending = true;
    this.decisionFeedback = `已选择「${label}」，正在发给电脑…`;
  }

  private onDemoChoice(): void {
    const raw = this.demoChoiceRequest;
    if (!raw) return;
    AppStorage.setOrCreate('wbDemoChoiceRequest', '');
    const choice = JSON.parse(raw) as Record<string, string>;
    const decision = this.decision;
    const decisionId = choice['decisionId'];
    if (!this.demoLiveEnabled || choice['sessionId'] !== this.bridgeSessionId ||
        !decision || decision.decisionId !== decisionId ||
        !decision.options.some(option => option.action === choice['action'])) {
      AppStorage.setOrCreate('wbDemoChoiceResult', JSON.stringify({
        decisionId, ok: false, message: '这条决策已失效'
      }));
      return;
    }
    this.demoChoiceId = decisionId;
    if (this.macConnection?.sendDecision(decisionId, choice['action']) !== true) {
      this.demoChoiceId = '';
      AppStorage.setOrCreate('wbDemoChoiceResult', JSON.stringify({
        decisionId, ok: false, message: '未连接电脑，请重试'
      }));
    }
  }

  /** 电脑对这次选择的处理结果 */
  private onDecisionResult(result: DecisionResult): void {
    if (this.demoChoiceId && result.decisionId === this.demoChoiceId) {
      this.demoChoiceId = '';
      AppStorage.setOrCreate('wbDemoChoiceResult', JSON.stringify(result));
    }
    this.decisionPending = false;
    this.decisionFeedback = result.message;
    this.decisionOk = result.ok;
  }

  /** 选项配色：黑白灰。允许类近黑实心，拒绝类白底描边，问答类浅灰 */
  private optionStyle(opt: DecisionOption): OptionStyle {
    if (opt.action === 'deny' || opt.action === 'reject') {
      return { background: '#FFFFFFFF', border: LINE, font: INK_SOFT } as OptionStyle;
    }
    if (opt.action === 'allow' || opt.action === 'allowAll') {
      return { background: INK, border: INK, font: '#FFFFFFFF' } as OptionStyle;
    }
    return { background: PAPER, border: LINE, font: INK } as OptionStyle;
  }

  /**
   * 实况窗决策卡按钮点击（EntryAbility 通过公共事件静默回传后写入 AppStorage）。
   * 桌面侧回传的是按钮 id（approve/reject），文案在决策选项里按 id 反查。
   * 这里做两件事：把实况窗刷成「已选择」并撤下选项按钮，再把选择发给电脑。
   */
  private onCardDecision(): void {
    const action = this.cardDecision;
    if (action.length === 0) {
      return;
    }
    if (action.startsWith(EVIDENCE_ACTION)) {
      AppStorage.setOrCreate('wbDecisionAction', '');
      this.openWechatEvidence(action.substring(EVIDENCE_ACTION.length));
      return;
    }
    let label = this.cardDecisionLabel;
    if (label.length === 0 && this.decision !== undefined) {
      for (let i = 0; i < this.decision.options.length; i++) {
        if (this.decision.options[i].action === action) {
          label = this.decision.options[i].label;
          break;
        }
      }
    }
    if (label.length === 0) {
      label = action;
    }
    // 清空后，下次点同一个选项也能再次触发
    AppStorage.setOrCreate('wbDecisionAction', '');
    AppStorage.setOrCreate('wbDecisionLabel', '');
    // 把统一实况窗原地刷成「已选择」态（DecisionLayout.status 置为已批准/已拒绝，按钮撤下）
    if (!this.demoLiveEnabled) this.liveCard?.applyChoice(action, label);
    this.submitDecision(action, label);
  }

  private openWechatEvidence(decisionId: string): void {
    const decision = this.decision;
    const bridgeUrl = this.agentUrl.trim();
    if (decision === undefined || (decision.type !== 'choice' && decision.type !== 'billing_reply') ||
        decision.decisionId !== decisionId ||
        this.mode !== SourceMode.REAL || this.bridgeSessionId.length === 0) {
      return;
    }
    if (!isUsbBridge(bridgeUrl)) {
      this.decisionFeedback = '截图回传需要 USB 专用 Bridge';
      this.decisionOk = false;
      return;
    }
    const params: WechatEvidenceContext = {
      bridgeUrl: bridgeUrl, sessionId: this.bridgeSessionId, decisionId: decisionId, prompt: decision.prompt,
      demoLive: this.demoLiveEnabled
    };
    this.openWechatScene(params);
  }

  private isMonthlyBilling(task: TaskState): boolean {
    return task.billingTask ?? /(?:月[度结]|全年|年度|今年|20\d{2}\s*年).*(?:账单|对[账帐]|账务|核对)|核对.*(?:账单|回款)|(?:monthly|month.end|annual|year.end).*(?:billing|reconcil)/i.test(task.title);
  }

  private openWechatDemo(): void {
    if (this.demoLiveEnabled && this.mode === SourceMode.REAL) {
      const pending = this.taskRepo.latest();
      if (pending && this.isMonthlyBilling(pending) && !isTerminal(pending.phase)) {
        this.demoBillingKey = `${pending.sessionId}:${pending.turn ?? pending.title}`;
        this.hasLiveView = this.demoLive.show(pending, true);
      }
      this.openWechatScene({
        bridgeUrl: this.agentUrl.trim(),
        sessionId: '',
        decisionId: '',
        prompt: '',
        demoLive: true
      });
      return;
    }
    this.openWechatScene();
  }

  private openWechatScene(params?: WechatEvidenceContext): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/WechatScene', params: params }).catch(() => {
      this.decisionFeedback = '无法打开微信场景，请重试';
      this.decisionOk = false;
    });
  }

  build() {
    // 外层 Scroll 负责滚动与占满屏幕；内层 Column 高度自适应，内容超出时可上下滚动
    Scroll() {
      Column({ space: 14 }) {
      Text('WorkBuddy 任务实况窗')
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .margin({ top: 24 })

      Button('微信场景演示')
        .fontSize(14)
        .height(44)
        .width('100%')
        .backgroundColor(INK)
        .fontColor(Color.White)
        .onClick(() => this.openWechatDemo())

      Row({ space: 8 }) {
        Circle({ width: 10, height: 10 })
          .fill(this.demoLiveEnabled || this.liveViewEnabled ? '#FF3B6D11' : '#FFA32D2D')
        Text(this.liveViewStatus)
          .fontSize(13)
          .fontColor('#FF5F5E5A')
          .layoutWeight(1)
        if (this.keepAliveStatus.length > 0) {
          Text(this.keepAliveStatus)
            .fontSize(12)
            .fontColor('#FF3B6D11')
        }
        if (!this.demoLiveEnabled && !this.notificationGranted) {
          Text('通知权限未开启')
            .fontSize(12)
            .fontColor('#FFA32D2D')
        }
      }
      .width('100%')

      // UI 预览模式：只展示预览面板，不连接电脑
      if (this.mode === SourceMode.PREVIEW) {
        UiPreviewPanel({ onTemplatePreview: (template: string) => {
          this.openWechatScene({ bridgeUrl: '', sessionId: '', decisionId: '', prompt: '', previewTemplate: template });
        } })
      }

      if (this.mode !== SourceMode.PREVIEW) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text('应用内自绘实况窗').fontSize(15).fontColor(INK).fontWeight(FontWeight.Medium).width('100%')
          Text(this.running ? '结束监听后可切换' : '开启后，只在模拟微信页显示胶囊和卡片')
            .fontSize(12).fontColor(INK_SOFT).width('100%')
        }
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.demoLiveEnabled })
          .enabled(!this.running)
          .accessibilityText('应用内自绘实况窗')
          .onChange((enabled: boolean) => this.setDemoLiveEnabled(enabled))
      }
      .width('100%').padding(12).backgroundColor(Color.White).borderRadius(12)

      Column({ space: 10 }) {
        Text(this.taskTitle)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .width('100%')
          .maxLines(2)
        Row({ space: 8 }) {
          Text(this.phaseText)
            .fontSize(14)
            .fontColor(phaseColor(this.phase))
          if (this.currentTool.length > 0) {
            Text(`工具：${this.currentTool}`)
              .fontSize(13)
              .fontColor('#FF5F5E5A')
          }
          Blank()
          Text(this.sourceStatus)
            .fontSize(12)
            .fontColor('#FF888780')
        }
        .width('100%')
        Text(this.detail)
          .fontSize(14)
          .fontColor('#FF444441')
          .width('100%')
          .maxLines(3)
        // 真实完成度未知（agent 的 total 会边执行边增长），运行中不展示假百分比
        Progress({ value: this.percent, total: 100, type: ProgressType.Linear })
          .width('100%')
          .color(INK)
        Row() {
          Text(this.hasTask && !this.isTerminalPhase() ? `已执行 ${this.done} 步` : `步骤 ${this.done}/${this.total}`)
            .fontSize(13)
            .fontColor('#FF5F5E5A')
          Blank()
          Text(`${this.percent}%`)
            .fontSize(13)
            .fontColor('#FF5F5E5A')
        }
        .width('100%')
      }
      .padding(16)
      .width('100%')
      .backgroundColor('#FFFFFFFF')
      .borderRadius(12)
      }

      // 权限确认卡：pending 且 Bridge 带来了权限请求内容时显示
      if (!this.demoLiveEnabled && this.mode !== SourceMode.PREVIEW &&
          this.phase === TaskPhase.PENDING && this.decision) {
        Column({ space: 12 }) {
          Row({ space: 8 }) {
            Text(this.decision!.type === 'approve_reject' ? '需要你的授权' : 'CodeBuddy 有一个问题')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor('#FF2B2B2E')
            Blank()
            if (this.decision!.risk.length > 0) {
              Text(`风险 ${this.decision!.risk}`)
                .fontSize(12)
                .fontColor('#FF8A8A8E')
            }
          }
          .width('100%')
          Text(this.decision!.prompt)
            .fontSize(14)
            .fontColor('#FF333333')
            .width('100%')
          if (this.decision!.arguments.length > 0) {
            Text(this.decision!.arguments)
              .fontSize(13)
              .fontFamily('monospace')
              .fontColor('#FF444441')
              .width('100%')
              .padding(10)
              .backgroundColor('#FFF4F4F5')
              .borderRadius(8)
              .maxLines(6)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Column({ space: 8 }) {
            ForEach(this.decision!.options, (opt: DecisionOption) => {
              Column({ space: 3 }) {
                Text(opt.label)
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.optionStyle(opt).font)
                  .width('100%')
                if (opt.description.length > 0) {
                  Text(opt.description)
                    .fontSize(12)
                    .fontColor(this.optionStyle(opt).font)
                    .width('100%')
                }
              }
              .padding({ top: 10, bottom: 10, left: 14, right: 14 })
              .width('100%')
              .backgroundColor(this.optionStyle(opt).background)
              .borderRadius(10)
              .border({ width: 1, color: this.optionStyle(opt).border })
              .alignItems(HorizontalAlign.Start)
              .opacity(this.decisionPending ? 0.5 : 1)
              .onClick(() => this.chooseOption(opt))
            }, (opt: DecisionOption) => `${opt.action}-${opt.label}`)
          }
          .width('100%')
          if (this.decision!.type !== 'approve_reject' && this.mode === SourceMode.REAL) {
            Button('回复或补充截图')
              .width('100%')
              .backgroundColor(INK)
              .enabled(!this.decisionPending)
              .onClick(() => this.openWechatEvidence(this.decision!.decisionId))
          }
          if (this.decisionFeedback.length > 0) {
            Text(this.decisionFeedback)
              .fontSize(13)
              .fontColor(this.decisionPending ? '#FF5F5E5A'
                : (this.decisionOk ? '#FF3B6D11' : '#FFA32D2D'))
              .width('100%')
          }
          if (this.mode === SourceMode.REAL) {
            Text(this.decisionPending ? '等待电脑处理…' : '也可以直接在电脑上处理')
              .fontSize(11)
              .fontColor('#FF8A8A8E')
              .width('100%')
          }
        }
        .padding(16)
        .width('100%')
        .backgroundColor('#FFFFFFFF')
        .borderRadius(12)
        .border({ width: 1, color: '#FFE5E5E5' })
        .alignItems(HorizontalAlign.Start)
      }

      // 数据来源切换
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Button('模拟数据')
            .fontSize(13)
            .height(34)
            .backgroundColor(this.mode === SourceMode.MOCK ? INK : PAPER)
            .fontColor(this.mode === SourceMode.MOCK ? Color.White : INK_SOFT)
            .layoutWeight(1)
            .onClick(() => {
              if (!this.running) {
                this.mode = SourceMode.MOCK;
              }
            })
          Button('同步 CodeBuddy')
            .fontSize(13)
            .height(34)
            .backgroundColor(this.mode === SourceMode.REAL ? INK : PAPER)
            .fontColor(this.mode === SourceMode.REAL ? Color.White : INK_SOFT)
            .layoutWeight(1)
            .onClick(() => {
              if (!this.running) {
                this.mode = SourceMode.REAL;
              }
            })
          Button('UI 预览')
            .fontSize(13)
            .height(34)
            .backgroundColor(this.mode === SourceMode.PREVIEW ? INK : PAPER)
            .fontColor(this.mode === SourceMode.PREVIEW ? Color.White : INK_SOFT)
            .layoutWeight(1)
            .onClick(() => {
              if (!this.running) {
                this.mode = SourceMode.PREVIEW;
              }
            })
        }
        .width('100%')
        if (this.mode === SourceMode.REAL) {
          TextInput({ text: this.agentUrl, placeholder: 'http://127.0.0.1:8787（USB）或 http://<电脑 IP>:8787（局域网）' })
            .fontSize(13)
            .height(36)
            .width('100%')
            .enabled(!this.running)
            .onChange((value: string) => {
              this.agentUrl = value;
            })
          Text('电脑上运行 agent/start-agent.sh，并照常在终端使用 CodeBuddy：手机自动同步它正在执行的任务')
            .fontSize(11)
            .fontColor('#FF888780')
            .width('100%')
        }
      }
      .width('100%')

      if (this.mode !== SourceMode.PREVIEW) {
      Button('模拟权限确认（查看卡片样式）')
        .fontSize(13)
        .height(36)
        .width('100%')
        .backgroundColor(INK)
        .fontColor(Color.White)
        .onClick(() => this.mockDecision())

      Row({ space: 12 }) {
        Button(this.running ? '监听中…' : '开始监听')
          .enabled(!this.running)
          .backgroundColor(INK)
          .fontColor(Color.White)
          .layoutWeight(1)
          .onClick(() => this.start())
        Button('结束实况窗')
          .backgroundColor('#FFFFFFFF')
          .fontColor(INK_SOFT)
          .border({ width: 1, color: LINE })
          .enabled(this.hasLiveView || this.running)
          .layoutWeight(1)
          .onClick(() => {
            this.stop();
          })
      }
      .width('100%')

      Column({ space: 6 }) {
        Text('事件日志')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .width('100%')
        if (this.eventLog.length === 0) {
          Text('暂无事件')
            .fontSize(12)
            .fontColor('#FF888780')
            .width('100%')
        }
        ForEach(this.eventLog, (item: string, index: number) => {
          Text(item)
            .fontSize(12)
            .fontColor('#FF5F5E5A')
            .width('100%')
        }, (item: string, index: number) => `${index}-${item}`)
      }
      .padding(16)
      .width('100%')
      .backgroundColor('#FFF8F8F5')
      .borderRadius(12)
      .alignItems(HorizontalAlign.Start)
      }
    }
    .padding({ left: 16, right: 16, bottom: 16 })
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    }
    .height('100%')
    .width('100%')
    .backgroundColor('#FFF7F7F8')
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring)
    .scrollBar(BarState.Auto)
  }

}
