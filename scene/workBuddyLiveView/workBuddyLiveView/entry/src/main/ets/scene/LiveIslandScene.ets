import { screenshot, window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pickEvidenceDocument, pickEvidencePhoto, takeEvidencePhoto } from '../capability/FloatingAttachments';
import { floatingLiveWindow } from '../liveview/window/FloatingLiveWindow';
import { DecisionOption, isTerminal, phaseLabel, TaskPhase, TaskState } from '../model/TaskState';
import { DecisionResult } from '../data/TaskStateManager';
import { WechatEvidenceContext, sendWechatEvidence } from '../data/WechatEvidence';
import { CardCopyResult, summarizeWechatCard, summarizeWechatProgress } from '../capability/WechatCardCopy';
import { ReplySpeech } from '../capability/ReplySpeech';

interface LiveTemplate {
  kind: string;
  title: string;
  headline: string;
  detail: string;
  status: string;
  done: number;
  total: number;
  options: DecisionOption[];
  voice: boolean;
  running: boolean;
  decisionId: string;
  progressKey?: string;
}

class SceneBridge {
  private goBack: () => void;
  private send: (draft: string, target: string) => void;
  private display: (state: string) => void;
  private voice: (action: string) => void;
  private choose: (action: string) => void;
  private summarize: (id: number, headline: string, detail: string, progressKey: string) => void;
  private capture: (source: string) => void;

  constructor(goBack: () => void, send: (draft: string, target: string) => void, display: (state: string) => void,
    voice: (action: string) => void, choose: (action: string) => void,
    summarize: (id: number, headline: string, detail: string, progressKey: string) => void, capture: (source: string) => void) {
    this.goBack = goBack;
    this.send = send;
    this.display = display;
    this.voice = voice;
    this.choose = choose;
    this.summarize = summarize;
    this.capture = capture;
  }

  exit(): void {
    this.goBack();
  }

  submitEvidence(draft: string, target: string): void {
    this.send(draft, target);
  }

  requestCardCopy(id: number, headline: string, detail: string, progressKey: string): void {
    this.summarize(id, headline, detail, progressKey);
  }

  updateIsland(state: string): void {
    this.display(state);
  }

  selectAttachment(source: string): void {
    this.capture(source);
  }

  voiceInput(action: string): void {
    this.voice(action);
  }

  chooseOption(action: string): void {
    this.choose(action);
  }
}

@Component
export struct LiveIslandScene {
  @Prop floating: boolean = false;
  private sceneWindow: window.Window | undefined = undefined;
  private active: boolean = false;
  private configureWindow: Promise<void> | undefined = undefined;
  private controller: webview.WebviewController = new webview.WebviewController();
  private evidenceContext: WechatEvidenceContext | undefined = undefined;
  private submitting: boolean = false;
  private capturing: boolean = false;
  private loaded: boolean = false;
  private linkedKey: string = '';
  private choiceId: string = '';
  private choiceTimeout: number = -1;
  private sceneParams?: WechatEvidenceContext;
  @StorageProp('wbDemoLiveTask') @Watch('syncDemoScene') demoTask: TaskState | null = null;
  @StorageProp('wbDemoLiveVisible') @Watch('syncDemoScene') demoVisible: boolean = false;
  @StorageProp('wbDemoLiveSettled') @Watch('syncDemoScene') demoSettled: boolean = false;
  @StorageProp('wbDemoLiveReceiptKey') @Watch('restoreDemoReceipt') demoReceiptKey: string = '';
  @StorageProp('wbDemoChoiceResult') @Watch('onChoiceResult') choiceResult: string = '';
  private speech = new ReplySpeech((text: string, done: boolean, error: string) => {
    if (this.active) {
      this.controller.runJavaScript(
        `receiveVoice(${JSON.stringify(text)}, ${done}, ${JSON.stringify(error)})`).catch(() => {});
    }
  });
  private bridge: SceneBridge = new SceneBridge(() => this.getUIContext().getRouter().back(),
    (draft: string, target: string) => { this.submitEvidence(draft, target); },
    (state: string) => { this.updateDemoIsland(state); },
    (action: string) => { this.voiceInput(action); },
    (action: string) => { this.chooseOption(action); },
    (id: number, headline: string, detail: string, progressKey: string) => {
      this.requestCardCopy(id, headline, detail, progressKey);
    }, (source: string) => { this.selectAttachment(source); });

  aboutToAppear(): void {
    this.active = true;
    if (this.floating) {
      this.sceneParams = {
        bridgeUrl: AppStorage.get<string>('wbFloatingBridgeUrl') ?? '',
        sessionId: '', decisionId: '', prompt: '', demoLive: true
      };
      return;
    }
    this.sceneParams = this.getUIContext().getRouter().getParams() as WechatEvidenceContext | undefined;
    this.evidenceContext = this.sceneParams;
    this.configureWindow = new Promise<void>((resolve: () => void) => {
      window.getLastWindow(this.getUIContext().getHostContext()).then((sceneWindow: window.Window) => {
        if (!this.active) {
          resolve();
          return;
        }
        this.sceneWindow = sceneWindow;
        sceneWindow.setWindowLayoutFullScreen(true)
          .then(() => sceneWindow.setSpecificSystemBarEnabled('status', false))
          .then(() => sceneWindow.setSpecificSystemBarEnabled('navigationIndicator', false))
          .then(() => resolve())
          .catch(() => resolve());
      }).catch(() => resolve());
    });
  }

  async aboutToDisappear(): Promise<void> {
    this.active = false;
    this.speech.cancel();
    clearTimeout(this.choiceTimeout);
    if (this.floating) return;
    await this.configureWindow;
    const sceneWindow = this.sceneWindow;
    if (sceneWindow) {
      await Promise.allSettled([
        sceneWindow.setSpecificSystemBarEnabled('status', true),
        sceneWindow.setSpecificSystemBarEnabled('navigationIndicator', true),
        sceneWindow.setWindowLayoutFullScreen(false)
      ]);
    }
  }

  private voiceInput(action: string): void {
    if (!this.active || !this.evidenceContext?.sessionId) return;
    if (action === 'start') {
      this.speech.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
    } else if (action === 'finish') {
      this.speech.finish();
    } else if (action === 'cancel') {
      this.speech.cancel();
    }
  }

  private syncDemoScene(): void {
    const params = this.sceneParams;
    if (!this.active || !this.loaded || !params?.demoLive || this.submitting || this.choiceId) {
      return;
    }
    const task = this.demoTask;
    if (!this.demoVisible || !task) {
      this.evidenceContext = undefined;
      this.linkedKey = '';
      this.controller.runJavaScript('hideSceneIsland()').catch(() => {});
      return;
    }
    const key = `${task.sessionId}:${task.turn ?? task.title}`;
    const decision = !this.demoSettled ? task.decision : undefined;
    const isProgress = !this.demoSettled && (task.phase === TaskPhase.PLANNING || task.phase === TaskPhase.WORKING);
    const ready = decision?.type === 'choice' || decision?.type === 'billing_reply';
    const canSupplement = isProgress && task.turn !== undefined && task.turn > 0;
    const prompt = decision?.prompt ?? task.title;
    this.evidenceContext = {
      bridgeUrl: params.bridgeUrl,
      sessionId: task.sessionId,
      decisionId: ready ? decision?.decisionId ?? '' : canSupplement ? `progress-reply-${task.turn}` : '',
      prompt: prompt,
      demoLive: true
    };
    const hasOptions = (decision?.options.length ?? 0) > 0;
    // 完成态（任务已结束，或被保留的旧卡片）与补充资料共用同一套布局，底部保留语音条
    const done = this.demoSettled;
    const kind = done ? 'done' : hasOptions ? 'decision' : isProgress || isTerminal(task.phase) ? 'progress' : 'evidence';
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
      status: hasOptions ? '待选择' : isProgress ? '进行中' : done && !isTerminal(task.phase) ? '已结束' : phaseLabel(task.phase),
      done: task.steps.done,
      total: task.steps.total,
      options: decision?.options ?? [],
      voice: canSupplement || ready,
      running: isProgress,
      decisionId: decision?.decisionId ?? '',
      progressKey: kind === 'progress' ? key : undefined
    };
    const newTask = key !== this.linkedKey;
    this.linkedKey = key;
    const expanded = AppStorage.get<boolean>('wbDemoLiveExpanded') === true;
    const received = this.demoReceiptKey === key;
    const target = this.replyTarget(this.evidenceContext);
    this.controller.runJavaScript(`syncLiveTemplate(${JSON.stringify(template)}, ${JSON.stringify(prompt)},
      ${ready || canSupplement}, ${this.demoSettled}, ${newTask}, ${expanded}, ${received}, ${JSON.stringify(target)})`).catch(() => {});
  }

  private async requestCardCopy(id: number, headline: string, detail: string, progressKey: string): Promise<void> {
    if (!this.active || !Number.isSafeInteger(id)) {
      return;
    }
    const resources = this.getUIContext().getHostContext()?.resourceManager;
    let result: CardCopyResult = { ok: false };
    if (resources && progressKey) {
      const task = this.demoTask;
      if (task && progressKey === this.linkedKey) {
        result = await summarizeWechatProgress(resources, progressKey, task.billingPrompt || task.title);
      }
    } else if (resources) {
      result = await summarizeWechatCard(resources, headline, detail);
    }
    if (this.active) {
      this.controller.runJavaScript(`receiveCardCopy(${id}, ${JSON.stringify(result)})`).catch(() => {});
    }
  }

  private replyTarget(context: WechatEvidenceContext): string {
    return JSON.stringify([context.sessionId, context.decisionId]);
  }

  private chooseOption(action: string): void {
    const task = this.demoTask;
    const decision = task?.decision;
    if (!this.active || this.choiceId || this.submitting) return;
    if (!task || !decision || this.demoSettled || !decision.options.some(option => option.action === action)) {
      this.controller.runJavaScript("finishEvidence(false, '这条决策已失效')").catch(() => {});
      return;
    }
    this.choiceId = decision.decisionId;
    this.choiceTimeout = setTimeout(() => {
      this.finishChoice(false, '未收到电脑回执，请检查连接');
    }, 23000);
    AppStorage.setOrCreate('wbDemoChoiceResult', '');
    AppStorage.setOrCreate('wbDemoChoiceRequest', JSON.stringify({
      sessionId: task.sessionId, decisionId: this.choiceId, action
    }));
  }

  private onChoiceResult(): void {
    if (!this.active || !this.choiceId || !this.choiceResult) return;
    const result = JSON.parse(this.choiceResult) as DecisionResult;
    if (result.decisionId === this.choiceId) this.finishChoice(result.ok, result.message);
  }

  private finishChoice(ok: boolean, message: string): void {
    this.submitting = true;
    this.choiceId = '';
    clearTimeout(this.choiceTimeout);
    if (ok) AppStorage.setOrCreate('wbDemoLiveReceiptKey', this.linkedKey);
    this.controller.runJavaScript(`finishEvidence(${ok}, ${JSON.stringify(message)})`)
      .catch(() => {}).finally(() => {
        this.submitting = false;
        this.syncDemoScene();
      });
  }

  private restoreDemoReceipt(): void {
    if (this.active && this.loaded && !this.submitting && this.linkedKey && this.linkedKey === this.demoReceiptKey) {
      this.controller.runJavaScript('restoreEvidenceReceipt()').catch(() => {});
    }
  }

  private updateDemoIsland(state: string): void {
    if (!this.active || !this.sceneParams?.demoLive) {
      return;
    }
    if (state === 'dismissed') {
      const request = AppStorage.get<number>('wbDemoDismissRequest') ?? 0;
      AppStorage.setOrCreate('wbDemoDismissRequest', request + 1);
    } else {
      AppStorage.setOrCreate('wbDemoLiveExpanded', state !== 'collapsed');
      if (this.floating) floatingLiveWindow.setPresentation(state).catch(() => {});
    }
  }

  private async selectAttachment(source: string): Promise<void> {
    if (!this.floating || this.capturing || !this.evidenceContext?.decisionId) return;
    if (source !== 'screen' && source !== 'folder' && source !== 'album' && source !== 'cam') return;
    const target = this.replyTarget(this.evidenceContext);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.capturing = true;
    let pixels: image.PixelMap | undefined;
    let packer: image.ImagePacker | undefined;
    try {
      if (source === 'screen') {
        // 选区截图（screenshot.pick）在部分机型不支持，改用全屏截图；该权限为 normal 级用户授权
        const auth = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context,
          ['ohos.permission.CUSTOM_SCREEN_CAPTURE']);
        if (!this.canAddAttachment(target)) return;
        if (auth.authResults[0] !== 0) {
          await this.controller.runJavaScript("note('请允许屏幕截图权限，或先用系统截图再从相册选择')");
          return;
        }
        // 先收起浮窗，避免把实况窗卡片本身拍进截图
        await floatingLiveWindow.setCapturing(true);
        await new Promise<void>((resolve: () => void) => setTimeout(resolve, 260));
      } else {
        await floatingLiveWindow.restoreMainWindow().catch(() => {});
        await floatingLiveWindow.setCapturing(true);
      }
      if (source === 'folder') {
        const document = await pickEvidenceDocument(context);
        if (document && this.canAddAttachment(target)) {
          await this.controller.runJavaScript('receiveFloatingDocument(' + JSON.stringify(document) + ')');
        }
        return;
      }
      pixels = source === 'screen' ? await screenshot.capture() :
        source === 'cam' ? await takeEvidencePhoto(context) : await pickEvidencePhoto();
      if (!pixels || !this.canAddAttachment(target)) return;
      const dimensions = (await pixels.getImageInfo()).size;
      const scale = Math.min(1, 792 / dimensions.width, 1450 / dimensions.height);
      if (scale < 1) await pixels.scale(scale, scale);
      packer = image.createImagePacker();
      const jpeg = await packer.packToData(pixels, { format: 'image/jpeg', quality: 75 });
      if (this.canAddAttachment(target)) {
        const base64 = new util.Base64Helper().encodeToStringSync(new Uint8Array(jpeg));
        const title = source === 'screen' ? '屏幕截图' : source === 'cam' ? '拍照凭证' : '相册图片';
        await this.controller.runJavaScript('receiveFloatingShot(' + JSON.stringify(base64) + ',' +
          JSON.stringify(title) + ')');
      }
    } catch (err) {
      const error = err as BusinessError;
      hilog.warn(0x0001, 'WbFloatingLive', 'image or file selection failed source=%{public}s code=%{public}d',
        source, error.code ?? 0);
      if (this.active) {
        let hint = source === 'screen' ?
          `全屏截图不可用（${error.code ?? 0}），请先用系统截图再从相册选择` : '无法添加所选资料，请重试';
        if (source === 'folder' && ['单个文件不能超过 2 MiB', '无法添加空文件', '文件读取不完整，请重新选择']
          .includes(error.message)) hint = error.message;
        this.controller.runJavaScript('note(' + JSON.stringify(hint) + ')').catch(() => {});
      }
    } finally {
      if (packer) await packer.release().catch(() => {});
      if (pixels) await pixels.release().catch(() => {});
      this.capturing = false;
      if (this.active) await floatingLiveWindow.setCapturing(false).catch(() => {});
    }
  }

  private canAddAttachment(target: string): boolean {
    return this.active && !!this.evidenceContext && target === this.replyTarget(this.evidenceContext);
  }

  private async submitEvidence(draft: string, target: string): Promise<void> {
    const context = this.evidenceContext;
    if (!this.active || this.submitting) {
      return;
    }
    if (!context?.decisionId) {
      this.controller.runJavaScript("finishEvidence(false, '电脑上没有待回复的问题，草稿已保留')")
        .catch(() => {});
      return;
    }
    if (target !== this.replyTarget(context)) {
      this.controller.runJavaScript("finishEvidence(false, '电脑上的回复目标已变更，草稿已保留')")
        .catch(() => {});
      return;
    }
    const key = this.linkedKey;
    this.submitting = true;
    try {
      const result = await sendWechatEvidence(context, draft);
      if (result.ok && key) {
        AppStorage.setOrCreate('wbDemoLiveReceiptKey', key);
      }
      if (this.active) {
        await this.controller.runJavaScript(`finishEvidence(${result.ok}, ${JSON.stringify(result.message)})`);
      }
    } catch (_) {
      if (this.active) {
        this.controller.runJavaScript("finishEvidence(false, '未收到电脑回执，草稿已保留')").catch(() => {});
      }
    } finally {
      this.submitting = false;
      this.syncDemoScene();
    }
  }

  build() {
    Column() {
      Web({ src: $rawfile('wechat_chat.html'), controller: this.controller })
        .backgroundColor(this.floating ? Color.Transparent : '#F6F8FC')
        .javaScriptAccess(true)
        .blockNetwork(true)
        .javaScriptProxy({
          object: this.bridge,
          name: 'wbBridge',
          methodList: ['exit', 'submitEvidence', 'updateIsland', 'voiceInput', 'chooseOption', 'requestCardCopy', 'selectAttachment'],
          controller: this.controller
        })
        .onPageEnd(() => {
          if (this.floating) {
            this.controller.runJavaScript('enableFloatingScene()').then(() => {
              this.loaded = true;
              this.syncDemoScene();
            }).catch(() => {});
            return;
          }
          this.loaded = true;
          if (this.sceneParams?.previewTemplate) {
            this.controller.runJavaScript(`previewLiveTemplate(${JSON.stringify(this.sceneParams.previewTemplate)})`)
              .catch(() => {});
          } else if (this.sceneParams?.demoLive) {
            this.syncDemoScene();
          } else if (this.evidenceContext?.decisionId) {
            this.controller.runJavaScript(
              `linkEvidenceQuestion(${JSON.stringify(this.evidenceContext.prompt)}, false, true, true, false, false,
                ${JSON.stringify(this.replyTarget(this.evidenceContext))})`)
              .catch(() => {});
          } else if (AppStorage.get<boolean>('wbDemoLiveEnabled') === true ||
              AppStorage.get<boolean>('wbFloatingLiveEnabled') === true) {
            this.controller.runJavaScript('hideSceneIsland()').catch(() => {});
          }
        })
        .width('100%')
        .height('100%')
    }
    .width('100%')
    .height('100%')
  }
}
