/** 决策选项 */
interface LockOption {
  label: string;
  description: string;
  action: string;
}

/** 按钮常态：半透明白（锁屏深色底） */
@Styles
function lockBtnNormal() {
  .backgroundColor('#33FFFFFF')
}

/** 按压态：加亮一档 */
@Styles
function lockBtnPressed() {
  .backgroundColor('#4DFFFFFF')
}

/**
 * 锁屏沉浸实况窗决策页：由 WbLockScreenExtension.onSessionCreate 经 loadContent(storage) 注入数据。
 * 实时渲染（非快照）：问题 Marquee 循环滚动；按钮真可点、带按压态；点击经 postCardAction call 后台投递不拉前台。
 */
@Entry
@Component
struct LvLockScreenCard {
  @LocalStorageProp('prompt') prompt: string = '需要你的决定';
  @LocalStorageProp('risk') risk: string = '中';
  @LocalStorageProp('optionsJson') optionsJson: string = '[]';
  @State selectedAction: string = '';
  @State feedback: string = '';

  private options(): LockOption[] {
    try {
      const arr = JSON.parse(this.optionsJson) as LockOption[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  private choose(opt: LockOption): void {
    this.selectedAction = opt.action;
    this.feedback = `已选择「${opt.label}」，正在提交…`;
    const params: Record<string, Object> = {
      'wbPage': 'decision',
      'wbAction': opt.action,
    };
    const action: Record<string, Object> = {
      'action': 'call',
      'abilityName': 'EntryAbility',
      'params': params,
    };
    postCardAction(this, action);
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 8 }) {
        Text('需要你的决定')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFFFF')
        Blank()
        Text(`风险 ${this.risk}`)
          .fontSize(12)
          .fontColor('#B3FFFFFF')
      }
      .width('100%')
      Marquee({ start: true, src: this.prompt, loop: -1, fromStart: true, step: 6 })
        .fontSize(14)
        .fontColor('#E6FFFFFF')
        .width('100%')
      Row({ space: 12 }) {
        ForEach(this.options(), (opt: LockOption) => {
          Button(opt.label)
            .height(40)
            .fontSize(14)
            .layoutWeight(1)
            .fontColor(this.selectedAction === opt.action ? '#FF1FBF9A' : '#FFFFFFFF')
            .stateStyles({ normal: lockBtnNormal, pressed: lockBtnPressed })
            .onClick(() => this.choose(opt))
        }, (opt: LockOption) => opt.action)
      }
      .width('100%')
      if (this.feedback.length > 0) {
        Text(this.feedback)
          .fontSize(12)
          .fontColor('#FF1FBF9A')
          .width('100%')
      }
    }
    .padding(16)
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}