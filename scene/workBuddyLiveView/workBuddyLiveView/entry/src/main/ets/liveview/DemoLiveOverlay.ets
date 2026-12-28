import { ComponentContent, UIContext } from '@kit.ArkUI';
import { DecisionOption, isTerminal, phaseLabel, runningPercent, TaskPhase, TaskState } from '../model/TaskState';

const INK = '#102836';
const MINT = '#006F63';

export interface DemoLiveActions {
  dismiss: () => void;
  choose: (decisionId: string, option: DecisionOption) => void;
  openEvidence: (decisionId: string) => void;
}

@Component
struct DemoLiveSurface {
  @StorageProp('wbDemoLiveTask') task: TaskState | null = null;
  @StorageProp('wbDemoLiveVisible') visible: boolean = false;
  @StorageLink('wbDemoLiveExpanded') expanded: boolean = false;
  @StorageProp('wbDemoComposerActive') composerActive: boolean = false;
  @StorageProp('wbDemoLiveBusy') busy: boolean = false;
  @StorageProp('wbDemoLiveFeedback') feedback: string = '';
  @State dragX: number = 0;
  actions: DemoLiveActions = {
    dismiss: () => {}, choose: () => {}, openEvidence: () => {}
  };

  @Builder
  private capsule(task: TaskState) {
    Row({ space: 8 }) {
      Image($rawfile('lv_capsule_icon.png')).width(19).height(19)
      Text(task.decision ? '等待确认' : phaseLabel(task.phase))
        .fontColor(INK).fontSize(13).fontWeight(FontWeight.Medium).maxLines(1)
      if (!task.decision && !isTerminal(task.phase)) {
        Text(`${task.steps.done} 步`).fontColor(MINT).fontSize(12).maxLines(1)
      }
    }
    .justifyContent(FlexAlign.Center)
    .width(174).height(39)
    .backgroundColor('#DAE8F8F8').backdropBlur(18).borderRadius(24)
    .border({ width: 1, color: '#F2FFFFFF' })
    .shadow({ radius: 12, color: '#30204355', offsetY: 4 })
    .accessibilityText('展开实况窗')
    .onClick(() => { this.expanded = true; })
  }

  @Builder
  private card(task: TaskState) {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Image($rawfile('lv_capsule_icon.png')).width(24).height(24)
        Text('WorkBuddy').fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK)
        Blank()
        Text(phaseLabel(task.phase)).fontSize(13).fontColor(MINT)
        Text('⌃').fontSize(18).fontColor(MINT)
      }
      .width('100%').height(30).accessibilityText('收起实况窗')
      .onClick(() => { this.expanded = false; })

      Text(task.decision?.prompt || task.title)
        .width('100%').fontColor(INK).fontSize(20).fontWeight(FontWeight.Bold)
        .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (task.decision) {
        if (task.decision.type === 'choice') {
          Button('补充微信截图').width('100%').height(40)
            .backgroundColor(MINT).enabled(!this.busy)
            .onClick(() => this.actions.openEvidence(task.decision!.decisionId))
        } else if (task.decision.arguments) {
          Text(task.decision.arguments).width('100%').fontColor(INK).fontSize(13)
            .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(task.decision.options, (option: DecisionOption) => {
            Button(option.label)
              .fontColor(INK).fontSize(13).height(34).margin({ right: 6, bottom: 4 })
              .backgroundColor('#C8FFFFFF').enabled(!this.busy)
              .onClick(() => this.actions.choose(task.decision!.decisionId, option))
          }, (option: DecisionOption) => option.action)
        }
        .width('100%')
        if (this.feedback) {
          Text(this.feedback).width('100%').fontColor(MINT).fontSize(13).maxLines(2)
        }
      } else {
        Text(task.detail).width('100%').fontColor('#39515F').fontSize(14)
          .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
        Progress({ value: isTerminal(task.phase) ? 100 : runningPercent(task), total: 100, type: ProgressType.Linear })
          .width('100%').color('#1FBF9A').backgroundColor('#B8CDCF')
      }
    }
    .width('94%').constraintSize({ maxWidth: 430 })
    .padding({ left: 20, right: 20, top: 15, bottom: 18 })
    .borderRadius(32).backdropBlur(18)
    .linearGradient({ angle: 122, colors: [['#F0F1FCFF', 0], ['#E3E6FAF5', 1]] })
    .border({ width: 1, color: '#F5FFFFFF' })
    .shadow({ radius: 20, color: '#35204755', offsetY: 8 })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      if (this.visible && this.task && !this.composerActive) {
        Column() {
          if (this.expanded) {
            this.card(this.task)
          } else {
            this.capsule(this.task)
          }
        }
        .margin({ top: this.expanded ? 47 : 6 })
        .translate({ x: this.dragX })
        .opacity(1 - Math.min(0.65, -this.dragX / 250))
        .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 8 })
          .onActionUpdate((event: GestureEvent) => { this.dragX = Math.min(0, event.offsetX); })
          .onActionEnd((event: GestureEvent) => {
            this.dragX = 0;
            if (event.offsetX <= -56) this.actions.dismiss();
          })
          .onActionCancel(() => { this.dragX = 0; }))
      }
    }
    .width('100%').height('100%')
    .hitTestBehavior(HitTestMode.Transparent)
  }
}

@Builder
function buildSurface(actions: DemoLiveActions) {
  DemoLiveSurface({ actions: actions })
}

export class DemoLiveOverlay {
  private content: ComponentContent<DemoLiveActions> | undefined;
  private current: TaskState | undefined;
  private dismissed: boolean = false;
  private readonly ui: UIContext;
  private readonly actions: DemoLiveActions;

  constructor(ui: UIContext, actions: DemoLiveActions) {
    this.ui = ui;
    this.actions = actions;
  }

  show(task: TaskState, questionOnly: boolean = false): boolean {
    const previous = this.current;
    const newTurn = !previous || previous.sessionId !== task.sessionId || this.nextTurn(previous, task);
    const question = task.phase === TaskPhase.PENDING && task.decision?.type === 'choice';
    if (newTurn) {
      this.dismissed = false;
    }
    this.current = task;
    if (newTurn || (questionOnly && question && previous?.decision?.decisionId !== task.decision?.decisionId)) {
      AppStorage.setOrCreate('wbDemoLiveExpanded', questionOnly && question);
    }
    AppStorage.setOrCreate('wbDemoLiveTask', task);
    if (this.dismissed || (questionOnly && !question)) {
      this.hide();
      return false;
    }
    AppStorage.setOrCreate('wbDemoLiveVisible', true);
    if (!this.content) {
      this.content = new ComponentContent(this.ui, wrapBuilder(buildSurface), this.actions);
      this.ui.getOverlayManager().addComponentContent(this.content);
    }
    return true;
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
    this.hide();
  }

  clear(): void {
    this.current = undefined;
    this.dismissed = false;
    this.hide();
    AppStorage.setOrCreate('wbDemoLiveExpanded', false);
  }

  private hide(): void {
    AppStorage.setOrCreate('wbDemoLiveVisible', false);
    if (this.content) {
      this.ui.getOverlayManager().removeComponentContent(this.content);
      this.content.dispose();
      this.content = undefined;
    }
  }
}
