import { common } from '@kit.AbilityKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { ReplySpeech } from '../capability/ReplySpeech';

const INK = '#172B3A';
const MUTED = '#4D6271';
const TEAL = '#2D756A';
const GLASS = '#CAFFFFFF';
const MODES: string[] = ['状态展示', '交互决策', '上下文获取'];
const DECISIONS: string[] = ['退款归类', '确认处理方式', '选择分组', '设定金额', '选择明细字段', '逐题回答', '核对后提交'];
const FIELDS: string[] = ['日期', '金额', '类别', '备注'];
const MONTHS: number[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
const WAVE: number[] = [5, 11, 18, 25, 14, 21, 9];
interface AttachmentAction {
  label: string;
  icon: Resource;
}

const ATTACHMENTS: AttachmentAction[] = [
  { label: '截图', icon: $rawfile('gallery_shot.svg') },
  { label: '拍照', icon: $rawfile('gallery_cam.svg') },
  { label: '相册', icon: $rawfile('gallery_album.svg') },
  { label: '文件', icon: $rawfile('gallery_folder.svg') }
];

const CHAT_ID = 'wb-gallery-chat';
const REPLY_ID = 'wb-gallery-reply';
const SPEND_BUCKETS: number[] = [2, 4, 7, 11, 9, 6, 5, 7, 6, 4, 3, 3, 2, 3, 2, 2, 1, 2, 1, 1];

enum Surface { Card, Capsule, Sending, Received, Hidden }
enum Input { Default, Draft, Attachments, Listening }

@Entry
@Component
struct LiveTemplateGallery {
  @State mode: number = 0;
  @State decision: number = 0;
  @State surface: Surface = Surface.Card;
  @State input: Input = Input.Default;
  @State receipt: boolean = false;
  @State screenshotSent: boolean = false;
  @State outcome: string = '';
  @State draft: string = '';
  @State transcript: string = '';
  @State notice: string = '';
  @State attachment: string = '';
  @State thumbnail?: image.PixelMap = undefined;
  @State attachmentUri: string = '';
  @State previewAttachment: boolean = false;
  @State month: number = 8;
  @State grouping: string = '按项目';
  @State fields: string[] = ['日期', '金额'];
  @State threshold: number = 1000;
  @State skipped: boolean = false;
  @State step: number = 0;
  @State editing: boolean = false;
  @State drag: number = 0;
  private alive: boolean = false;
  @State recordingHeld: boolean = false;
  private voiceStartY: number = 0;
  private cancelHold: boolean = false;
  private lastInput: Input = Input.Default;
  private timer: number = -1;
  private speechTimer: number = -1;
  private attachmentRequest: number = 0;
  private speech: ReplySpeech = new ReplySpeech((text: string, done: boolean, error: string) => {
    if (!this.alive || this.input !== Input.Listening) return;
    this.transcript = text;
    if (done) {
      clearTimeout(this.speechTimer);
      this.recordingHeld = false;
      this.input = error ? this.lastInput : Input.Draft;
      if (!error) this.draft = (this.draft ? this.draft + ' ' + text : text).slice(0, 260);
      this.notice = error;
    }
  });

  aboutToAppear(): void {
    this.alive = true;
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.stopPending();
    this.removeAttachment();
  }

  private stopPending(): void {
    clearTimeout(this.timer);
    ++this.attachmentRequest;
    this.cancelSpeech();
  }

  private cancelSpeech(): void {
    clearTimeout(this.speechTimer);
    this.speech.cancel();
    this.recordingHeld = false;
    if (this.input === Input.Listening) this.input = this.lastInput;
  }

  private reset(mode: number = this.mode, decision: number = this.decision): void {
    this.stopPending();
    this.mode = mode;
    this.decision = decision;
    this.surface = Surface.Card;
    this.input = Input.Default;
    this.receipt = false;
    this.screenshotSent = false;
    this.outcome = '';
    this.draft = '';
    this.notice = '';
    this.month = 8;
    this.grouping = '按项目';
    this.fields = ['日期', '金额'];
    this.threshold = 1000;
    this.step = 0;
    this.skipped = false;
    this.editing = false;
    this.drag = 0;
    this.removeAttachment();
  }

  private toggleSurface(): void {
    if (this.surface === Surface.Sending) return;
    this.cancelSpeech();
    this.previewAttachment = false;
    this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
      this.surface = this.surface === Surface.Card ? (this.receipt ? Surface.Received : Surface.Capsule) : Surface.Card;
    });
  }

  private send(outcome: string): void {
    if (this.surface === Surface.Sending || this.receipt) return;
    this.cancelSpeech();
    this.outcome = outcome;
    this.surface = Surface.Sending;
    this.timer = setTimeout(() => {
      if (this.alive) this.completeSend(Surface.Received);
    }, 1000);
  }

  private sendDraft(): void {
    if (this.surface !== Surface.Card || this.receipt) return;
    if (!this.thumbnail) {
      this.send(this.draft.trim() || this.attachment);
      return;
    }
    this.screenshotSent = true;
    this.outcome = '';
    this.notice = '';
    this.completeSend(Surface.Card);
  }

  private completeSend(surface: Surface): void {
    this.receipt = true;
    this.surface = surface;
    this.input = Input.Default;
    this.draft = '';
    this.removeAttachment();
  }

  private toggleField(field: string): void {
    this.fields = this.fields.includes(field) ? this.fields.filter((value: string) => value !== field) :
      FIELDS.filter((value: string) => value === field || this.fields.includes(value));
  }

  private advanceStep(skip: boolean = false): void {
    if (this.step === 0) this.skipped = skip;
    if (this.editing) {
      this.editing = false;
      this.step = 3;
    } else {
      this.step++;
    }
  }

  private editAnswer(step: number): void {
    this.step = step;
    this.editing = true;
  }

  private startVoice(held: boolean): void {
    if (this.input === Input.Listening || this.receipt) return;
    this.lastInput = this.input === Input.Draft ? Input.Draft : Input.Default;
    this.input = Input.Listening;
    this.transcript = '';
    this.notice = '';
    this.recordingHeld = held;
    this.cancelHold = false;
    this.speech.start(this.getUIContext().getHostContext() as common.UIAbilityContext);
    this.speechTimer = setTimeout(() => this.finishVoice(), 30000);
  }

  private finishVoice(): void {
    if (this.input !== Input.Listening) return;
    if (this.cancelHold) {
      this.cancelSpeech();
      return;
    }
    this.speech.finish();
  }

  private openKeyboard(): void {
    this.input = Input.Draft;
    setTimeout(() => {
      if (this.alive && this.surface === Surface.Card && this.input === Input.Draft) {
        this.getUIContext().getFocusController().requestFocus(REPLY_ID);
      }
    }, 80);
  }

  private visibleInput(): Input {
    return this.recordingHeld && this.input === Input.Listening ? this.lastInput : this.input;
  }

  private markedSpending(): number {
    return SPEND_BUCKETS.slice(this.threshold / 100).reduce((sum: number, count: number) => sum + count, 0);
  }

  private removeAttachment(): void {
    const old = this.thumbnail;
    this.thumbnail = undefined;
    this.attachment = '';
    this.attachmentUri = '';
    this.previewAttachment = false;
    old?.release().catch(() => {});
  }

  private async addAttachment(source: string): Promise<void> {
    const request = ++this.attachmentRequest;
    let uri = '';
    let snapshot: image.PixelMap | undefined = undefined;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      if (source === '截图') {
        snapshot = await this.getUIContext().getComponentSnapshot().get(CHAT_ID);
      } else if (source === '相册') {
        const options = new photoAccessHelper.PhotoSelectOptions();
        options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
        options.maxSelectNumber = 1;
        uri = (await new photoAccessHelper.PhotoViewPicker().select(options)).photoUris[0] ?? '';
      } else if (source === '拍照') {
        const photo = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], {
          cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK
        });
        if (photo.resultCode === 0) uri = photo.resultUri;
      } else {
        const options = new picker.DocumentSelectOptions();
        options.maxSelectNumber = 1;
        uri = (await new picker.DocumentViewPicker(context).select(options))[0] ?? '';
      }
      if (!this.alive || request !== this.attachmentRequest || (!uri && !snapshot)) {
        await snapshot?.release();
        return;
      }
      this.removeAttachment();
      this.thumbnail = snapshot;
      this.attachmentUri = source === '文件' ? '' : uri;
      this.attachment = source === '截图' ? '退款约定截图' : source === '文件' ? '已选文件' : '已选照片';
      this.input = Input.Draft;
      this.notice = '';
    } catch (_) {
      if (this.alive && request === this.attachmentRequest) this.notice = '无法添加资料，请重试';
    }
  }

  private category(): string {
    return this.mode === 2 ? '月度对账' : this.mode === 1 && this.decision > 0 ? '差旅报销' : '全年对账';
  }

  private capsuleStatus(): string {
    if (this.surface === Surface.Sending) return '正在发送';
    if (this.surface === Surface.Received) return '发送完成';
    if (this.mode === 0) return this.month + '/12 个月';
    return this.mode === 1 ? '待选择' : '缺依据';
  }

  private cardStatus(): string {
    if (this.receipt) return this.screenshotSent ? '已发送' : '已收到';
    if (this.input === Input.Listening) return '正在听';
    if (this.draft.trim() || this.attachment) return '待发送';
    if (this.mode === 0) return this.month === 12 ? '核对完成' : '正在核对 ' + (this.month + 1) + ' 月';
    return this.mode === 1 ? '待选择' : '1 项待补充';
  }

  private stepTitle(step: number): string {
    return ['报销明细按什么分组？', '明细里显示哪些字段？', '多少元起标为大额？', '核对 3 项设置'][step];
  }

  private cardTitle(): string {
    if (this.receipt) return this.screenshotSent ? '内容已完成发送' : '回复已收到';
    if (this.mode === 0) return '全年账单与回款核对';
    if (this.mode === 2) return '这笔退款算在哪个月？';
    if (this.decision >= 5) return this.stepTitle(this.decision === 6 && !this.editing ? 3 : this.step);
    return ['跨月退款按哪天归类？', '两份凭证要合并吗？', this.stepTitle(0),
      this.stepTitle(2), this.stepTitle(1)][this.decision];
  }

  private cardDetail(): string {
    if (this.receipt) return this.screenshotSent ? '' : '电脑已收到你的回复';
    if (this.mode === 0) return '12 笔回款金额不符，6 月有跨月退款。';
    if (this.mode === 2) return '请补充双方约定，或上传相关截图。';
    return this.decision === 0 ? '6 月下单，7 月退款。请选择入账月份。' : '';
  }

  @Builder
  iconButton(icon: Resource, label: string, action: () => void, primary: boolean = false, size: number = 44) {
    Button({ type: ButtonType.Circle, stateEffect: true }) {
      SymbolGlyph(icon).fontSize(size < 40 ? 16 : 20).fontColor([primary ? Color.White : TEAL])
    }
    .width(size).height(size).padding(0).backgroundColor(primary ? TEAL : GLASS)
    .border({ width: 0.7, color: '#E8FFFFFF', radius: size / 2 })
    .borderRadius(size / 2).clip(true).accessibilityText(label).onClick(action)
  }

  @Builder
  speechButton(wide: boolean, compact: boolean = false) {
    Button({ type: wide ? ButtonType.Normal : ButtonType.Circle, stateEffect: true }) {
      if (wide) {
        Text('点击或按住说').fontSize(14).fontColor(INK)
      } else {
        SymbolGlyph($r('sys.symbol.mic')).fontSize(compact ? 16 : 20).fontColor([TEAL])
      }
    }
    .layoutWeight(wide ? 1 : 0).width(wide ? undefined : compact ? 32 : 44).height(compact ? 32 : 44)
    .padding(0).backgroundColor(wide || compact ? Color.Transparent : GLASS)
    .border({ width: wide || compact ? 0 : 0.7, color: '#E8FFFFFF', radius: compact ? 16 : 22 })
    .borderRadius(compact ? 16 : 22).clip(true)
    .accessibilityText('点击或按住说').enabled(!this.receipt)
    .onTouch((event: TouchEvent) => {
      if (event.touches.length === 0) return;
      const y = event.touches[0].windowY;
      if (event.type === TouchType.Down) this.voiceStartY = y;
      if (event.type === TouchType.Move && this.recordingHeld) this.cancelHold = this.voiceStartY - y > 42;
    })
    .gesture(GestureGroup(GestureMode.Exclusive,
      LongPressGesture({ duration: 320 })
        .onAction(() => this.startVoice(true))
        .onActionEnd(() => { if (this.recordingHeld) this.finishVoice(); })
        .onActionCancel(() => this.cancelSpeech()),
      TapGesture().onAction(() => this.startVoice(false))
    ))
  }

  @Builder
  capsule() {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: 12 }) {
        Text(this.mode === 1 && this.decision === 0 ? '跨月退款' : this.category())
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#F8FBFF')
        if (this.surface === Surface.Sending) {
          LoadingProgress().width(17).height(17).color('#A8EBDC')
        } else {
          Stack() {
            Circle({ width: 17, height: 17 }).fill('#1D2635')
            Circle({ width: 6, height: 6 }).fill('#52749D')
          }
        }
        Text(this.capsuleStatus()).fontSize(13).fontWeight(FontWeight.Medium)
          .fontColor(this.mode === 1 && this.surface === Surface.Capsule ? '#F5CC83' : '#A8EBDC')
      }
      .padding({ left: 17, right: 17 })
    }
    .height(42).backgroundColor('#101217')
    .accessibilityDescription('展开实况窗').onClick(() => this.toggleSurface())
  }

  @Builder
  cardHeader() {
    Row({ space: 7 }) {
      Image($rawfile('workbuddy_glass.png')).width(24).height(24).objectFit(ImageFit.Contain)
      Text(this.category()).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
      Row({ space: 4 }) {
        Circle({ width: 5, height: 5 }).fill(this.receipt || this.mode === 0 ? TEAL :
          this.mode === 1 ? '#B95448' : '#977028')
        Text(this.cardStatus()).fontSize(11).fontWeight(FontWeight.Medium)
          .fontColor(this.receipt || this.mode === 0 ? TEAL : this.mode === 1 ? '#97463F' : '#825817')
      }
      .padding({ left: 8, right: 8, top: 5, bottom: 5 })
      .backgroundColor(this.receipt || this.mode === 0 ? '#ECFFF5' : this.mode === 1 ? '#FFF3F0' : '#FFF6E1')
      .borderRadius(14)
    }
    .width('100%').height(30)
    .accessibilityDescription('点击标题收起实况窗').onClick(() => this.toggleSurface())
  }

  @Builder
  progressControls() {
    Row({ space: 8 }) {
      Row({ space: 3 }) {
        ForEach(MONTHS, (month: number) => {
          Column({ space: 4 }) {
            Row().width('100%').height(6)
              .backgroundColor(month === 6 ? '#D9A257' : month <= this.month ? '#448B7D' : '#C8D8E0')
              .border({ width: month === this.month + 1 ? 1 : 0, color: TEAL }).borderRadius(4)
            Text(month.toString()).fontSize(10).fontColor(month <= this.month + 1 ? INK : MUTED)
          }
          .layoutWeight(1).justifyContent(FlexAlign.Center)
        }, (month: number) => month.toString())
      }
      .layoutWeight(1).height(44).padding({ left: 8, right: 8 }).backgroundColor(GLASS).borderRadius(17)
      .accessibilityText('已核完 ' + this.month + ' 个月，共 12 个月')
      this.speechButton(false)
    }
    .width('100%')
  }

  @Builder
  choice(title: string, detail: string, selected: boolean, action: () => void) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Column({ space: 2 }) {
        Text(title).fontSize(14).fontWeight(FontWeight.Medium).fontColor(selected ? TEAL : INK)
          .maxLines(1).minFontSize(10).maxFontSize(14)
        if (detail) {
          Text(detail).fontSize(11).fontColor(MUTED).maxLines(1)
        }
      }
    }
    .layoutWeight(1).height(46).padding({ left: 5, right: 5 })
    .border({ width: selected ? 1 : 0.7, color: selected ? TEAL : '#ECFFFFFF', radius: 17 })
    .borderRadius(17).clip(true).backgroundColor(selected ? '#EFFBF6' : GLASS)
    .shadow({ radius: 6, color: '#173A5662', offsetY: 3 }).onClick(action)
  }

  @Builder
  action(title: string, run: () => void, enabled: boolean = true) {
    Button(title, { type: ButtonType.Capsule }).fontSize(13).height(36).fontWeight(FontWeight.Medium)
      .fontColor(Color.White).backgroundColor(TEAL).enabled(enabled).onClick(run)
  }

  @Builder
  groupChoices() {
    Row({ space: 7 }) {
      this.choice('按项目', '3 个项目', this.grouping === '按项目' && !this.skipped, () => {
        this.grouping = '按项目';
        this.skipped = false;
      })
      this.choice('按城市', '4 座城市', this.grouping === '按城市' && !this.skipped, () => {
        this.grouping = '按城市';
        this.skipped = false;
      })
    }
    .width('100%')
  }

  @Builder
  fieldChoices() {
    Column({ space: 5 }) {
      Row({ space: 7 }) {
        this.choice('日期', this.fields.includes('日期') ? '已选' : '', this.fields.includes('日期'),
          () => this.toggleField('日期'))
        this.choice('金额', this.fields.includes('金额') ? '已选' : '', this.fields.includes('金额'),
          () => this.toggleField('金额'))
      }
      Row({ space: 7 }) {
        this.choice('类别', this.fields.includes('类别') ? '已选' : '', this.fields.includes('类别'),
          () => this.toggleField('类别'))
        this.choice('备注', this.fields.includes('备注') ? '已选' : '', this.fields.includes('备注'),
          () => this.toggleField('备注'))
      }
    }
    .width('100%')
  }

  @Builder
  amountControls() {
    Column() {
      Row() {
        Text('¥' + this.threshold.toLocaleString() + ' 及以上').fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK)
        Blank()
        Text('标记 ' + this.markedSpending() + ' 笔').fontSize(12).fontColor(TEAL)
      }
      Row({ space: 2 }) {
        ForEach(SPEND_BUCKETS, (count: number, index: number) => {
          Column().layoutWeight(1).height(3 + count * 2)
            .backgroundColor(index >= this.threshold / 100 ? TEAL : '#AEC5C8').borderRadius(2)
        }, (count: number, index: number) => index.toString())
      }
      .width('100%').height(26).alignItems(VerticalAlign.Bottom).padding({ left: 9, right: 9 })
      Slider({ value: this.threshold, min: 0, max: 2000, step: 100 })
        .selectedColor(TEAL).trackColor('#B9CED0').blockColor(Color.White)
        .accessibilityText('大额标记起始金额').onChange((value: number) => { this.threshold = value; })
      Row() {
        Text('¥0').fontSize(10).fontColor(MUTED)
        Blank()
        Text('¥2,000').fontSize(10).fontColor(MUTED)
      }
    }
    .width('100%')
  }

  @Builder
  reviewRow(label: string, value: string, step: number) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 8 }) {
        Text(label).fontSize(13).fontColor(MUTED)
        Blank()
        Text(value).fontSize(13).fontColor(INK).maxLines(1)
        Text('›').fontSize(19).fontColor(TEAL)
      }
      .padding({ left: 9, right: 8 })
    }
    .width('100%').height(36).borderRadius(10).backgroundColor(GLASS).onClick(() => this.editAnswer(step))
  }

  @Builder
  reviewControls() {
    Column({ space: 4 }) {
      this.reviewRow('分组方式', this.skipped ? '待补充' : this.grouping, 0)
      this.reviewRow('明细字段', this.fields.join('、'), 1)
      this.reviewRow('大额标记', '¥' + this.threshold.toLocaleString() + ' 及以上', 2)
      Row({ space: 8 }) {
        if (this.skipped) {
          this.action('去补答', () => this.editAnswer(0))
        }
        this.action('提交', () => this.send(this.grouping + ' · ' + this.fields.join('、') + ' · ¥' + this.threshold),
          !this.skipped && this.fields.length > 0)
      }
      .width('100%').justifyContent(FlexAlign.End)
    }
    .width('100%')
  }

  @Builder
  questionControls(step: number) {
    Column({ space: 6 }) {
      if (step === 0) {
        this.groupChoices()
      } else if (step === 1) {
        this.fieldChoices()
      } else {
        this.amountControls()
      }
      Row({ space: 8 }) {
        if (this.decision === 5 && !this.editing) {
          if (step === 0) {
            Button('暂时跳过').fontSize(12).fontColor(TEAL).backgroundColor(Color.Transparent)
              .onClick(() => this.advanceStep(true))
          } else {
            Button('上一题').fontSize(12).fontColor(TEAL).backgroundColor(Color.Transparent)
              .onClick(() => { this.step--; })
          }
        }
        this.speechButton(false)
        if (this.decision >= 5) {
          this.action(this.editing ? '保存并返回' : step === 2 ? '核对设置' : '下一题',
            () => this.advanceStep(), step !== 1 || this.fields.length > 0)
        } else {
          this.action(step === 1 ? '应用 (' + this.fields.length + ')' : '应用', () => {
            this.send(step === 0 ? this.grouping : step === 1 ? this.fields.join('、') : '¥' + this.threshold + ' 及以上');
          }, step !== 1 || this.fields.length > 0)
        }
      }
      .width('100%').justifyContent(FlexAlign.End)
    }
    .width('100%')
  }

  @Builder
  decisionControls() {
    if (this.decision === 0) {
      Row({ space: 7 }) {
        this.choice('按订单日', '计入 6 月', false, () => this.send('按订单日计入 6 月'))
        this.choice('按退款日', '计入 7 月', false, () => this.send('按退款日计入 7 月'))
        this.speechButton(false)
      }
      .width('100%')
    } else if (this.decision === 1) {
      Column({ space: 5 }) {
        Text('邮件     票号 …68021436     ¥368.00').fontSize(13).fontColor(INK)
          .width('100%').padding(7).backgroundColor(GLASS).borderRadius(8)
        Text('相册     票号 …68021436     ¥368.00').fontSize(13).fontColor(INK)
          .width('100%').padding(7).backgroundColor(GLASS).borderRadius(8)
        Row({ space: 7 }) {
          this.choice('留待核对', '', false, () => this.send('保留两份原件，留待核对'))
          this.choice('合并为 1 笔', '¥368.00', true, () => this.send('合并为 1 笔 · ¥368.00'))
          this.speechButton(false)
        }
        .width('100%')
      }
      .width('100%')
    } else if ((this.decision === 5 && this.step === 3) || (this.decision === 6 && !this.editing)) {
      this.reviewControls()
    } else {
      if (this.decision === 5 && !this.editing) {
        Text('第 ' + (this.step + 1) + ' 题，共 3 题').width('100%').fontSize(12).fontColor(TEAL)
      }
      this.questionControls(this.decision >= 5 ? this.step : this.decision === 2 ? 0 : this.decision === 4 ? 1 : 2)
    }
  }

  @Builder
  replyRail() {
    Row({ space: 8 }) {
      Row() {
        this.iconButton($r('sys.symbol.keyboard'), '键盘输入', () => this.openKeyboard())
        Column().width(1).height(17).backgroundColor('#202D756A')
        this.speechButton(true)
      }
      .layoutWeight(1).height(44).backgroundColor(GLASS).borderRadius(23)
      this.iconButton($r('sys.symbol.plus'), '添加资料', () => { this.input = Input.Attachments; })
    }
    .width('100%').enabled(!this.receipt)
  }

  @Builder
  attachmentMenu() {
    Row({ space: 8 }) {
      Row() {
        ForEach(ATTACHMENTS, (action: AttachmentAction) => {
          Button({ type: ButtonType.Capsule, stateEffect: true }) {
            Column({ space: 2 }) {
              Image(action.icon).width(19).height(19).objectFit(ImageFit.Contain)
              Text(action.label).fontSize(10).fontColor(action.label === '截图' ? TEAL : MUTED)
            }
          }
          .layoutWeight(1).height(45).padding(0).backgroundColor(Color.Transparent)
          .accessibilityText(action.label).onClick(() => { this.addAttachment(action.label); })
        }, (action: AttachmentAction) => action.label)
      }
      .layoutWeight(1).height(48).padding({ left: 4, right: 4 })
      .linearGradient({ angle: 120, colors: [['#EFFFFFFF', 0], ['#A1FFFFFF', 1]] })
      .border({ width: 1, color: '#E8FFFFFF', radius: 24 }).borderRadius(24).clip(true)
      .shadow({ radius: 8, color: '#1A3A5662', offsetY: 3 })
      this.iconButton($r('sys.symbol.xmark'), '收起添加菜单', () => {
        this.input = this.draft || this.attachment ? Input.Draft : Input.Default;
      })
    }
    .width('100%')
  }

  @Builder
  attachmentThumbnail() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      if (this.thumbnail) {
        Image(this.thumbnail).width(34).height(34).objectFit(ImageFit.Cover).borderRadius(8).clip(true)
      } else if (this.attachmentUri) {
        Image(this.attachmentUri).width(34).height(34).objectFit(ImageFit.Cover).borderRadius(8).clip(true)
      } else {
        Image($rawfile('gallery_folder.svg')).width(19).height(19)
      }
    }
    .width(37).height(37).padding(0).backgroundColor('#E1F2EE')
    .border({ width: 0.7, color: Color.White, radius: 9 }).borderRadius(9).clip(true)
    .accessibilityText(this.attachment).accessibilityDescription('打开附件预览')
    .onClick(() => { this.previewAttachment = !this.previewAttachment; })
  }

  @Builder
  attachmentPreview() {
    Column({ space: 7 }) {
      if (this.thumbnail) {
        Image(this.thumbnail).width('100%').height(154).objectFit(ImageFit.Contain)
      } else if (this.attachmentUri) {
        Image(this.attachmentUri).width('100%').height(154).objectFit(ImageFit.Contain)
      }
      Row({ space: 9 }) {
        this.action('移除资料', () => this.removeAttachment())
        this.action('完成', () => { this.previewAttachment = false; })
      }
      .justifyContent(FlexAlign.End).width('100%')
    }
    .padding(8).backgroundColor(GLASS).borderRadius(15).width('100%')
  }

  @Builder
  listeningControls() {
    Row({ space: 8 }) {
      if (this.attachment) {
        this.attachmentThumbnail()
      }
      Row({ space: 2 }) {
        ForEach(WAVE, (height: number) => {
          Column().width(2).height(height).backgroundColor(TEAL).borderRadius(2)
        }, (height: number) => height.toString())
      }
      Text(this.transcript || (this.recordingHeld ? '松开结束 · 上滑取消' : '正在听…'))
        .fontSize(14).fontColor(INK).layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (!this.recordingHeld) {
        this.iconButton($r('sys.symbol.checkmark'), '结束收音', () => this.finishVoice(), true)
        this.iconButton($r('sys.symbol.xmark'), '取消收音', () => this.cancelSpeech())
      }
    }
    .height(44).padding({ left: 9, right: 9 }).width('100%').backgroundColor('#E4FBF4').borderRadius(23)
  }

  @Builder
  inputControls() {
    if (this.visibleInput() === Input.Listening) {
      this.listeningControls()
    } else if (this.visibleInput() === Input.Attachments) {
      this.attachmentMenu()
    } else {
      Row({ space: 8 }) {
        Row({ space: 2 }) {
          if (this.attachment) {
            this.attachmentThumbnail()
          }
          TextInput({ text: this.draft, placeholder: this.attachment ? '补充说明…' : '输入回复…' })
            .id(REPLY_ID).layoutWeight(1).height(42).padding({ left: this.attachment ? 4 : 10, right: 2 })
            .fontSize(13).fontColor(INK).backgroundColor(Color.Transparent)
            .maxLength(260).onChange((value: string) => { this.draft = value; })
          this.speechButton(false, true)
          if (this.draft.trim() || this.attachment) {
            this.iconButton($r('sys.symbol.arrow_up'), '发送回复', () => this.sendDraft(), true, 32)
          }
        }
        .layoutWeight(1).height(48).padding({ left: 5, right: 6 })
        .linearGradient({ angle: 120, colors: [['#F7FFFFFF', 0], ['#B0FFFFFF', 1]] })
        .border({ width: 1, color: '#E8FFFFFF', radius: 24 }).borderRadius(24).clip(true)
        .shadow({ radius: 8, color: '#1A3A5662', offsetY: 3 })
        this.iconButton($r('sys.symbol.plus'), '添加资料', () => {
          this.previewAttachment = false;
          this.input = Input.Attachments;
        })
      }
      .width('100%')
    }
  }

  @Builder
  card() {
    Column({ space: 12 }) {
      this.cardHeader()
      Column({ space: 5 }) {
        Text(this.cardTitle()).fontSize(20).fontWeight(FontWeight.Bold).fontColor(INK)
          .width('100%').maxLines(1).minFontSize(15).maxFontSize(20)
        if (this.cardDetail()) {
          Text(this.cardDetail()).fontSize(13).fontColor(MUTED)
            .width('100%').maxLines(1).minFontSize(11).maxFontSize(13)
        }
      }
      .width('100%')
      Stack({ alignContent: Alignment.Bottom }) {
        Column() {
          if (this.receipt) {
            this.replyRail()
          } else if (this.visibleInput() !== Input.Default) {
            this.inputControls()
          } else if (this.mode === 0) {
            this.progressControls()
          } else if (this.mode === 1) {
            this.decisionControls()
          } else {
            this.replyRail()
          }
        }
        .width('100%').opacity(this.recordingHeld ? 0.01 : 1)
        if (this.recordingHeld) {
          Column() {
            this.listeningControls()
          }
          .width('100%').hitTestBehavior(HitTestMode.None)
        }
      }
      .width('100%')
    }
    .width('100%').constraintSize({ maxWidth: 420, minHeight: 192 }).padding(16)
    .justifyContent(FlexAlign.SpaceBetween).alignItems(HorizontalAlign.Start)
    .linearGradient({ angle: 128, colors: [['#F9FCFF', 0], ['#F6EDF9', 0.43], ['#DEFAF5', 1]] })
    .border({ width: 1, color: '#F2FFFFFF' }).borderRadius(32)
    .shadow({ radius: 18, color: '#284A647C', offsetY: 9 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })).animation({ duration: 210 }))
  }

  @Builder
  selectors() {
    Row({ space: 6 }) {
      ForEach(MODES, (name: string, index: number) => {
        Button(name).layoutWeight(1).height(38).fontSize(13).fontWeight(FontWeight.Medium)
          .fontColor(index === this.mode ? Color.White : INK)
          .backgroundColor(index === this.mode ? '#244D51' : '#CDFFFFFF')
          .accessibilitySelected(index === this.mode).onClick(() => this.reset(index, 0))
      }, (name: string) => name)
    }
    .width('100%')
    if (this.mode === 1) {
      Scroll() {
        Row({ space: 7 }) {
          ForEach(DECISIONS, (name: string, index: number) => {
            Button(name).padding({ left: 11, right: 11 }).height(32).fontSize(12)
              .fontColor(index === this.decision ? '#14594D' : MUTED)
              .backgroundColor(index === this.decision ? '#DCFFF4' : '#B3FFFFFF')
              .border({ width: 1, color: index === this.decision ? '#65A79D' : '#E6FFFFFF' })
              .accessibilitySelected(index === this.decision).onClick(() => this.reset(1, index))
          }, (name: string) => name)
        }
      }
      .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
    }
  }

  @Builder
  sampleChat() {
    Column({ space: 9 }) {
      Text('林嘉 · 财务').fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK).width('100%')
      Text('这笔退款 11 月 30 日申请，12 月 2 日到账。')
        .fontSize(13).fontColor(INK).padding(9).backgroundColor(Color.White).borderRadius(11)
      Row() {
        Blank()
        Text('按双方约定，计入 11 月。').fontSize(13).fontColor(INK)
          .padding(9).backgroundColor('#C7EADB').borderRadius(11)
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start).width('100%').constraintSize({ maxWidth: 420 })
    .padding(14).backgroundColor('#DDEAEA').borderRadius(18).id(CHAT_ID)
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        this.iconButton($r('sys.symbol.chevron_left'), '返回首页', () => this.getUIContext().getRouter().back())
        Text('实况窗模板').fontSize(21).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
        Button('重置').fontSize(13).height(34).fontColor(TEAL).backgroundColor(GLASS).onClick(() => this.reset())
      }
      .padding({ left: 14, right: 16, top: 6, bottom: 8 }).width('100%')
      Scroll() {
        Column({ space: 16 }) {
          this.selectors()
          if (this.surface !== Surface.Hidden) {
            Column() {
              if (this.surface === Surface.Card) {
                this.card()
              } else {
                this.capsule()
              }
            }
            .width('100%').translate({ x: this.drag })
            .parallelGesture(PanGesture({ direction: PanDirection.Left, distance: 18 })
              .onActionUpdate((event: GestureEvent) => {
                if (this.surface !== Surface.Sending &&
                    !this.recordingHeld && (this.surface !== Surface.Card || this.mode !== 1 ||
                      (this.decision !== 3 && !(this.decision >= 5 && this.step === 2)))) {
                  this.drag = Math.min(0, event.offsetX);
                }
              })
              .onActionEnd(() => {
                if (this.drag < -65) {
                  this.stopPending();
                  this.surface = Surface.Hidden;
                }
                this.drag = 0;
              })
              .onActionCancel(() => { this.drag = 0; }))
          } else {
            this.action('重新显示实况窗', () => this.reset())
          }
          if (this.mode === 0) {
            Row({ space: 9 }) {
              Text('已核对 ' + this.month + ' / 12 月').fontSize(13).fontColor(MUTED).layoutWeight(1)
              this.action('完成下一月', () => {
                this.getUIContext().animateTo({ duration: 180 }, () => { this.month++; });
              }, this.month < 12 && !this.receipt && this.surface !== Surface.Sending)
            }
            .width('100%').constraintSize({ maxWidth: 420 })
          }
          if (this.surface === Surface.Card && this.previewAttachment) {
            this.attachmentPreview()
          }
          if (this.mode === 2 || this.input === Input.Attachments) {
            this.sampleChat()
          }
          if (this.receipt && this.outcome) {
            Text(this.outcome).fontSize(13).fontColor(TEAL).maxLines(3)
          }
          if (this.notice) {
            Text(this.notice).fontSize(13).fontColor('#98443B')
          }
          if (this.surface !== Surface.Hidden && this.surface !== Surface.Sending) {
            Text(this.surface === Surface.Card ? '点按卡片标题收起 · 左滑移除' : '点按胶囊展开 · 左滑移除')
              .fontSize(12).fontColor(MUTED)
          }
          Text('本地演示').fontSize(11).fontColor(MUTED)
        }
        .padding({ left: 15, right: 15, top: 8, bottom: 22 }).width('100%')
      }
      .layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
    }
    .width('100%').height('100%')
    .linearGradient({ angle: 154, colors: [['#F5F9FD', 0], ['#E1EAF7', 0.31], ['#DBF3EE', 0.67], ['#CDD9F1', 1]] })
  }
}
