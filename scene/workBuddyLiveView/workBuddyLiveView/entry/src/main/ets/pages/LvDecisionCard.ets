import { hilog } from '@kit.PerformanceAnalysisKit';

/** 决策选项（与 agent 下发的 decision.options 对齐） */
interface CardOption {
  label: string;
  description: string;
  action: string;
}

/**
 * 实况窗自定义扩展区决策卡页面：由 WbCardExtension.onRender 通过 CardInfo.storage 注入数据。
 * 数据经 UIContext.getSharedLocalStorage() 读取（@LocalStorageProp 在此 SDK 绑不上 CardInfo.storage）。
 * 紧凑布局（单行问题 + 并排按钮），避免超出扩展区高度被裁切；克制配色（炭黑主按钮 + 浅灰次按钮）。
 */
@Entry
@Component
struct LvDecisionCard {
  @State feedback: string = '';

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
    this.feedback = `已选择「${opt.label}」`;
    hilog.info(0x0001, 'LvDecisionCard', 'choose action=%{public}s', opt.action);
    const params: Record<string, Object> = {
      'wbPage': 'decision',
      'wbAction': opt.action,
    };
    const action: Record<string, Object> = {
      'action': 'router',
      'abilityName': 'EntryAbility',
      'params': params,
    };
    postCardAction(this, action);
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(this.promptText())
          .fontSize(13)
          .fontColor('#FF333333')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`风险 ${this.riskText()}`)
          .fontSize(10)
          .fontColor('#FF8A8A8E')
      }
      .width('100%')
      Row({ space: 8 }) {
        ForEach(this.options(), (opt: CardOption) => {
          Button(opt.label)
            .height(32)
            .fontSize(12)
            .layoutWeight(1)
            .backgroundColor(opt.action === 'reject' ? '#FFF2F2F3' : '#FF2B2B2E')
            .fontColor(opt.action === 'reject' ? '#FF444441' : Color.White)
            .onClick(() => this.choose(opt))
        }, (opt: CardOption) => opt.action)
      }
      .width('100%')
      if (this.feedback.length > 0) {
        Text(this.feedback)
          .fontSize(10)
          .fontColor('#FF5F5E5A')
          .width('100%')
      }
    }
    .padding(10)
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}