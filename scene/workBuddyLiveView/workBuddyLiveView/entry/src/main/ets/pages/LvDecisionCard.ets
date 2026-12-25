import { hilog } from '@kit.PerformanceAnalysisKit';

/** 决策选项（与 agent 下发的 decision.options 对齐） */
interface CardOption {
  label: string;
  description: string;
  action: string;
}

/** 按钮常态背景：半透明深 tint（非全白） */
@Styles
function btnNormalStyle() {
  .backgroundColor('#1A000000')
}

/** 按压态背景：加深一档 */
@Styles
function btnPressedStyle() {
  .backgroundColor('#33000000')
}

/**
 * 实况窗自定义扩展区决策卡页面：由 WbCardExtension.onRender 通过 CardInfo.storage 注入数据。
 * 数据经 UIContext.getSharedLocalStorage() 读取。紧凑布局：
 * 头部「待决策 + 风险」；问题正常换行显示（实况窗扩展区是静态快照，不支持 Marquee 滚动）。
 */
@Entry
@Component
struct LvDecisionCard {
  @State selectedAction: string = '';

  private shared(): LocalStorage | undefined {
    return this.getUIContext().getSharedLocalStorage();
  }

  private promptText(): string {
    const s = this.shared();
    const p = s ? s.get<string>('prompt') : undefined;
    return p ?? '需要你的决定';
  }

  private riskText(): string {
    const s = this.shared();
    const r = s ? s.get<string>('risk') : undefined;
    return r ?? '中';
  }

  private options(): CardOption[] {
    const s = this.shared();
    const o = s ? s.get<string>('optionsJson') : undefined;
    try {
      const arr = JSON.parse(o ?? '[]') as CardOption[];
      return Array.isArray(arr) ? arr : [];
    } catch (e) {
      return [];
    }
  }

  private choose(opt: CardOption): void {
    this.selectedAction = opt.action;
    hilog.info(0x0001, 'LvDecisionCard', 'choose action=%{public}s', opt.action);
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
    Column({ space: 10 }) {
      Text(this.promptText())
        .fontSize(13)
        .fontColor('#FF333333')
        .width('100%')
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 8 }) {
        ForEach(this.options(), (opt: CardOption) => {
          Button(opt.label)
            .height(26)
            .fontSize(11)
            .layoutWeight(1)
            .fontColor(this.selectedAction === opt.action ? '#FF1FBF9A' : '#FF333333')
            .stateStyles({ normal: btnNormalStyle, pressed: btnPressedStyle })
            .onClick(() => this.choose(opt))
        }, (opt: CardOption) => opt.action)
      }
      .width('100%')
    }
    .padding(8)
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}