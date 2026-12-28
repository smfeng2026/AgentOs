import { window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { TaskState } from '../model/TaskState';
import { WechatEvidenceContext, sendWechatEvidence } from '../source/WechatEvidence';

class SceneBridge {
  private goBack: () => void;
  private send: (draft: string) => void;
  private display: (state: string) => void;

  constructor(goBack: () => void, send: (draft: string) => void, display: (state: string) => void) {
    this.goBack = goBack;
    this.send = send;
    this.display = display;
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
  private composerActive: boolean = false;
  @StorageProp('wbDemoLiveTask') @Watch('onDemoTaskChanged') demoTask: TaskState | null = null;
  private bridge: SceneBridge = new SceneBridge(() => this.getUIContext().getRouter().back(),
    (draft: string) => { this.submitEvidence(draft); },
    (state: string) => { this.updateDemoIsland(state); });

  aboutToAppear(): void {
    this.active = true;
    this.evidenceContext = this.getUIContext().getRouter().getParams() as WechatEvidenceContext | undefined;
    if (this.evidenceContext?.demoLive) {
      this.setComposerActive(true);
    }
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
    this.setComposerActive(false);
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

  private setComposerActive(active: boolean): void {
    if (this.composerActive !== active) {
      this.composerActive = active;
      AppStorage.setOrCreate('wbDemoComposerActive', active);
    }
  }

  private onDemoTaskChanged(): void {
    if (!this.active || !this.composerActive || this.submitting ||
        this.demoTask?.decision?.decisionId === this.evidenceContext?.decisionId) {
      return;
    }
    this.controller.runJavaScript('hideSceneIsland()').then(() => {
      this.setComposerActive(false);
    }).catch(() => {});
  }

  private updateDemoIsland(state: string): void {
    if (!this.active || !this.composerActive) {
      return;
    }
    if (state === 'dismissed') {
      const request = AppStorage.get<number>('wbDemoDismissRequest') ?? 0;
      AppStorage.setOrCreate('wbDemoDismissRequest', request + 1);
      this.setComposerActive(false);
    } else {
      AppStorage.setOrCreate('wbDemoLiveExpanded', state === 'expanded');
    }
  }

  private async submitEvidence(draft: string): Promise<void> {
    const context = this.evidenceContext;
    if (!this.active || this.submitting || !context?.decisionId) {
      return;
    }
    this.submitting = true;
    try {
      const result = await sendWechatEvidence(context, draft);
      if (this.active) {
        await this.controller.runJavaScript(`finishEvidence(${result.ok}, ${JSON.stringify(result.message)})`);
      }
    } finally {
      this.submitting = false;
      this.onDemoTaskChanged();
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
          methodList: ['exit', 'submitEvidence', 'updateIsland'],
          controller: this.controller
        })
        .onPageEnd(() => {
          if (this.evidenceContext?.decisionId) {
            const expanded = !this.composerActive || AppStorage.get<boolean>('wbDemoLiveExpanded') === true;
            this.controller.runJavaScript(
              `linkEvidenceQuestion(${JSON.stringify(this.evidenceContext.prompt)}, ${this.composerActive}, ${expanded})`)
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
