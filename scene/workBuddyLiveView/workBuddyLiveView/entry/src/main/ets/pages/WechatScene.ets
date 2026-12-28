import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { TaskState } from '../model/TaskState';
import { WechatEvidenceContext, sendWechatEvidence } from '../source/WechatEvidence';
import { ReplySpeech } from '../source/ReplySpeech';

class SceneBridge {
  private goBack: () => void;
  private send: (draft: string) => void;
  private display: (state: string) => void;
  private voice: (action: string) => void;

  constructor(goBack: () => void, send: (draft: string) => void, display: (state: string) => void,
    voice: (action: string) => void) {
    this.goBack = goBack;
    this.send = send;
    this.display = display;
    this.voice = voice;
  }

  exit(): void {
    this.goBack();
  }

  submitEvidence(draft: string): void {
    this.send(draft);
  }

  updateIsland(state: string): void {
    this.display(state);
  }

  voiceInput(action: string): void {
    this.voice(action);
  }
}

@Entry
@Component
struct WechatScene {
  private sceneWindow: window.Window | undefined;
  private active: boolean = false;
  private configureWindow: Promise<void> | undefined;
  private controller: webview.WebviewController = new webview.WebviewController();
  private evidenceContext: WechatEvidenceContext | undefined;
  private submitting: boolean = false;
  private loaded: boolean = false;
  private linkedKey: string = '';
  private sceneParams?: WechatEvidenceContext;
  @StorageProp('wbDemoLiveTask') @Watch('syncDemoScene') demoTask: TaskState | null = null;
  @StorageProp('wbDemoLiveVisible') @Watch('syncDemoScene') demoVisible: boolean = false;
  @StorageProp('wbDemoLiveSettled') @Watch('syncDemoScene') demoSettled: boolean = false;
  @StorageProp('wbDemoLiveReceiptKey') @Watch('restoreDemoReceipt') demoReceiptKey: string = '';
  private speech = new ReplySpeech((text: string, done: boolean, error: string) => {
    if (this.active) {
      this.controller.runJavaScript(
        `receiveVoice(${JSON.stringify(text)}, ${done}, ${JSON.stringify(error)})`).catch(() => {});
    }
  });
  private bridge: SceneBridge = new SceneBridge(() => this.getUIContext().getRouter().back(),
    (draft: string) => { this.submitEvidence(draft); },
    (state: string) => { this.updateDemoIsland(state); },
    (action: string) => { this.voiceInput(action); });

  aboutToAppear(): void {
    this.active = true;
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
    if (!this.active || !this.loaded || !params?.demoLive || this.submitting) {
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
    const decision = task.decision;
    const hasQuestion = decision?.type === 'choice' || decision?.type === 'billing_reply';
    const ready = hasQuestion && !this.demoSettled;
    const prompt = hasQuestion ? decision?.prompt ?? task.title : task.title;
    this.evidenceContext = {
      bridgeUrl: params.bridgeUrl,
      sessionId: task.sessionId,
      decisionId: ready ? decision?.decisionId ?? '' : '',
      prompt: prompt,
      demoLive: true
    };
    if (key === this.linkedKey) {
      this.controller.runJavaScript(
        `updateEvidenceQuestion(${JSON.stringify(prompt)}, ${ready}, ${this.demoSettled})`).catch(() => {});
      return;
    }
    this.linkedKey = key;
    const expanded = AppStorage.get<boolean>('wbDemoLiveExpanded') === true;
    const received = this.demoReceiptKey === key;
    this.controller.runJavaScript(
      `linkEvidenceQuestion(${JSON.stringify(prompt)}, true, ${expanded}, ${ready}, ${this.demoSettled}, ${received})`)
      .catch(() => {});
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
      AppStorage.setOrCreate('wbDemoLiveExpanded', state === 'expanded');
    }
  }

  private async submitEvidence(draft: string): Promise<void> {
    const context = this.evidenceContext;
    if (!this.active || this.submitting) {
      return;
    }
    if (!context?.decisionId) {
      this.controller.runJavaScript("finishEvidence(false, '电脑上没有待回复的问题，草稿已保留')")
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
        .javaScriptAccess(true)
        .blockNetwork(true)
        .javaScriptProxy({
          object: this.bridge,
          name: 'wbBridge',
          methodList: ['exit', 'submitEvidence', 'updateIsland', 'voiceInput'],
          controller: this.controller
        })
        .onPageEnd(() => {
          this.loaded = true;
          if (this.sceneParams?.demoLive) {
            this.syncDemoScene();
          } else if (this.evidenceContext?.decisionId) {
            this.controller.runJavaScript(
              `linkEvidenceQuestion(${JSON.stringify(this.evidenceContext.prompt)})`)
              .catch(() => {});
          } else if (AppStorage.get<boolean>('wbDemoLiveEnabled') === true) {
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
