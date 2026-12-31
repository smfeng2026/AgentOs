import { TaskPhase, TaskState, Decision, isTerminal, phaseLabel } from '../model/TaskState';
import { MockStatusSource } from '../source/MockStatusSource';
import { BackgroundKeepAlive } from '../source/BackgroundKeepAlive';
import { MacConnectionService } from '../source/MacConnectionService';
import { TaskEvent, DecisionResult, taskStateFromEvent } from '../source/TaskStateManager';
import { TaskRepository } from '../source/TaskRepository';
import { floatingLiveWindow } from '../liveview/FloatingLiveWindow';
import { DemoLiveOverlay } from '../liveview/DemoLiveOverlay';
import { WechatEvidenceContext } from '../source/WechatEvidence';
import { common } from '@kit.AbilityKit';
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

/** 数据来源模式 */
enum SourceMode {
  MOCK = 'mock',
  /** 经电脑侧 Bridge 同步终端里 CodeBuddy 的任务进度 */
  REAL = 'real',
}

@Entry
@Component
struct Index {
  @State phase: TaskPhase = TaskPhase.WORKING;
  @State phaseText: string = '空闲';
  @State demoLiveEnabled: boolean = false;
  @State liveViewStatus: string = '悬浮窗 · 等待监听';
  @State running: boolean = false;
  @State hasLiveView: boolean = false;
  @State eventLog: string[] = [];
  @State mode: SourceMode = SourceMode.REAL;
  @State agentUrl: string = DEFAULT_AGENT_URL;
  @State sourceStatus: string = '';
  @State decision: Decision | undefined = undefined;
  private demoLive: DemoLiveOverlay = new DemoLiveOverlay();
  private demoTaskKey: string = '';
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
  @StorageLink('wbDemoChoiceRequest') @Watch('onDemoChoice') demoChoiceRequest: string = '';
  @StorageLink('wbDemoDismissRequest') @Watch('dismissDemoLive') demoDismissRequest: number = 0;

  async aboutToAppear(): Promise<void> {
    this.context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.keepAlive = new BackgroundKeepAlive(this.context, this.context.abilityInfo.bundleName,
      this.context.abilityInfo.name);
    this.mockSource = new MockStatusSource((state: TaskState) => {
      this.onTaskState(state, true);
    });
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
    this.mockSource?.stop();
    this.macConnection?.stop();
    floatingLiveWindow.close().catch(() => {});
  }

  /** 首页不再展示决策卡，选择与跳转相关的提示改用轻提示 */
  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (err) {
      hilog.warn(DOMAIN, TAG, 'toast failed: %{public}s', JSON.stringify(err));
    }
  }

  private async onTaskState(state: TaskState, showBillingDemo: boolean = false): Promise<void> {
    this.phase = state.phase;
    this.phaseText = phaseLabel(state.phase);
    this.decision = state.decision;

    const log = this.eventLog.slice(Math.max(0, this.eventLog.length - 5));
    log.push(`${new Date().toLocaleTimeString()}  ${this.phaseText}  ${state.detail}`);
    this.eventLog = log;

    this.hasLiveView = this.demoLive.show(state, showBillingDemo);
    const location = this.demoLiveEnabled ? '微信场景' : '悬浮窗';
    this.liveViewStatus = this.hasLiveView ?
      (state.phase === TaskPhase.PENDING ? location + ' · 待处理' : location + ' · 正在显示') :
      this.demoLive.isDismissed() ? '本轮实况窗已隐藏，继续监听' : location + ' · 等待电脑任务';
    if (!this.demoLiveEnabled) {
      floatingLiveWindow.setVisible(this.hasLiveView).catch((err: BusinessError) => {
        this.liveViewStatus = '悬浮窗显示失败（' + (err.code ?? 0) + '）';
      });
    }
  }

  private dismissDemoLive(): void {
    this.demoLive.dismiss();
    this.hasLiveView = false;
    this.liveViewStatus = '本轮实况窗已隐藏，继续监听';
    floatingLiveWindow.setVisible(false).catch(() => {});
  }

  private setDemoLiveEnabled(enabled: boolean): void {
    this.demoLiveEnabled = enabled;
    AppStorage.setOrCreate('wbDemoLiveEnabled', enabled);
    this.demoLive.clear();
    this.liveViewStatus = enabled ? '应用内自绘 · 等待监听' : '悬浮窗 · 等待监听';
    this.hasLiveView = false;
  }

  private onAgentIdle(): void {
    this.bridgeSessionId = '';
    this.demoTaskKey = '';
    this.demoBaselineKey = '';
    this.hasLiveView = this.demoLive.settle();
    this.liveViewStatus = this.hasLiveView ? '电脑会话已结束，实况窗已保留' : '实况窗 · 等待任务';
    this.phaseText = '空闲';
  }

  private async start(): Promise<void> {
    if (this.running) {
      return;
    }
    this.running = true;
    this.eventLog = [];
    this.demoTaskKey = '';
    this.demoBaselineKey = '';
    this.firstBridgeEvent = true;
    this.demoLive.clear();
    this.hasLiveView = false;
    const url = this.agentUrl.trim();
    if (this.mode === SourceMode.REAL && !url.startsWith('http://') && !url.startsWith('https://')) {
      this.sourceStatus = '请先填写电脑地址（USB 填 http://127.0.0.1:8787，局域网填 http://<电脑IP>:8787）';
      this.running = false;
      return;
    }
    if (!this.demoLiveEnabled && this.context) {
      AppStorage.setOrCreate('wbFloatingBridgeUrl', this.mode === SourceMode.REAL ? url : '');
      AppStorage.setOrCreate('wbFloatingLiveEnabled', true);
      try {
        await floatingLiveWindow.prepare(this.context);
      } catch (err) {
        const code = (err as BusinessError).code ?? 0;
        this.liveViewStatus = '悬浮窗初始化失败（' + code + '）';
        this.sourceStatus = code === 201 ? '请检查当前安装包是否具备系统悬浮窗权限' : '设备未能创建全局悬浮窗';
        AppStorage.setOrCreate('wbFloatingLiveEnabled', false);
        this.running = false;
        return;
      }
    }
    this.liveViewStatus = this.demoLiveEnabled ? '应用内自绘 · 等待电脑任务' : '悬浮窗 · 等待电脑任务';
    if (this.mode === SourceMode.MOCK) {
      this.sourceStatus = '模拟数据';
      this.mockSource?.start();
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
    if (monthlyBilling && !state.decision && event.billingFollowup?.type === 'billing_reply') {
      state.phase = TaskPhase.PENDING;
      state.decision = event.billingFollowup;
    }
    const canReply = state.phase === TaskPhase.PENDING && !!state.decision?.decisionId;
    if (initial && snapshot && (canReply || isTerminal(state.phase))) this.demoBaselineKey = taskKey;
    // 自绘卡片对所有 CodeBuddy 任务显示；baseline 只用于跳过刚连上时已结束的轮次
    if (!snapshot && taskKey !== this.demoBaselineKey &&
        (canReply || !isTerminal(state.phase))) {
      this.demoTaskKey = taskKey;
    }
    // 连接时的快照只用于建立基线，等当前连接收到新任务或新决策再显示。
    if (snapshot && !this.demoLiveEnabled && !this.hasLiveView) return;
    this.acceptState(state, this.demoTaskKey === taskKey);
  }

  private async stop(): Promise<void> {
    this.bridgeSessionId = '';
    this.mockSource?.stop();
    this.macConnection?.stop();
    this.macConnection = undefined;
    this.demoLive.clear();
    this.hasLiveView = false;
    AppStorage.setOrCreate('wbFloatingLiveEnabled', false);
    await floatingLiveWindow.close().catch(() => {});
    await this.keepAlive?.stop();
    this.keepAliveStatus = '';
    this.running = false;
    this.phaseText = '已停止';
    this.liveViewStatus = '实况窗 · 已结束';
    this.sourceStatus = '';
  }

  private onDemoChoice(): void {
    const raw = this.demoChoiceRequest;
    if (!raw) return;
    AppStorage.setOrCreate('wbDemoChoiceRequest', '');
    const choice = JSON.parse(raw) as Record<string, string>;
    const decision = this.decision;
    const decisionId = choice['decisionId'];
    if (this.mode === SourceMode.MOCK && decision?.decisionId === decisionId &&
        decision.options.some(option => option.action === choice['action'])) {
      AppStorage.setOrCreate('wbDemoChoiceResult', JSON.stringify({
        decisionId, ok: true, message: '模拟选择已收到'
      }));
      return;
    }
    if (choice['sessionId'] !== this.bridgeSessionId ||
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
  }

  private isMonthlyBilling(task: TaskState): boolean {
    return task.billingTask ?? /(?:月[度结]|全年|年度|今年|20\d{2}\s*年).*(?:账单|对[账帐]|账务|核对)|(?:核对|核实|比对|对一遍|对一下|对一对).*(?:账单|回款|应收|实收|账务)|(?:账单|对[账帐]|账务|回款|应收|实收).*(?:核对|核实|比对|对一遍|对一下|对一对|重新计算|按月)|按月.*(?:账单|对[账帐]|回款|应收|实收|核对)|(?:monthly|month.end|annual|year.end).*(?:billing|reconcil)/i.test(task.title);
  }

  private openWechatDemo(): void {
    if (this.demoLiveEnabled && this.mode === SourceMode.REAL) {
      const pending = this.taskRepo.latest();
      if (pending && !isTerminal(pending.phase)) {
        this.demoTaskKey = `${pending.sessionId}:${pending.turn ?? pending.title}`;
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
      this.toast('无法打开微信场景，请重试');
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

      Button('实况窗模板')
        .fontSize(14)
        .height(44)
        .width('100%')
        .backgroundColor(Color.White)
        .fontColor(INK)
        .border({ width: 1, color: LINE })
        .onClick(() => {
          this.getUIContext().getRouter().pushUrl({ url: 'pages/LiveTemplateGallery' }).catch(() => {
            this.toast('无法打开实况窗模板，请重试');
          });
        })

      Row({ space: 8 }) {
        Circle({ width: 10, height: 10 })
          .fill(this.running ? '#FF3B6D11' : '#FFA32D2D')
        Text(this.liveViewStatus)
          .fontSize(13)
          .fontColor('#FF5F5E5A')
          .layoutWeight(1)
        if (this.keepAliveStatus.length > 0) {
          Text(this.keepAliveStatus)
            .fontSize(12)
            .fontColor('#FF3B6D11')
        }
      }
      .width('100%')

      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text('应用内自绘实况窗').fontSize(15).fontColor(INK).fontWeight(FontWeight.Medium).width('100%')
          Text(this.running ? '结束监听后可切换' : '开启时在模拟微信页显示，关闭时使用全局悬浮窗')
            .fontSize(12).fontColor(INK_SOFT).width('100%')
        }
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.demoLiveEnabled })
          .enabled(!this.running)
          .accessibilityText('应用内自绘实况窗')
          .onChange((enabled: boolean) => this.setDemoLiveEnabled(enabled))
      }
      .width('100%').padding(12).backgroundColor(Color.White).borderRadius(12)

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
        if (this.sourceStatus.length > 0) {
          Text(this.sourceStatus)
            .fontSize(12)
            .fontColor(INK_SOFT)
            .width('100%')
        }
      }
      .width('100%')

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
