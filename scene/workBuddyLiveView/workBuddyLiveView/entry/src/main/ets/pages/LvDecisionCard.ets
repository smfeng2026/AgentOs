/**
 * 实况窗自定义扩展区决策卡页面：由 WbCardExtension.onRender 通过 CardInfo.storage 注入数据。
 * 数据经 UIContext.getSharedLocalStorage() 读取。本页只展示问题（单行 Marquee 循环滚动）+ 风险；
 * 可点选项由系统 serviceButtons 渲染（见 WbLiveView 决策分支），不在本页自绘按钮。
 */
@Entry
@Component
struct LvDecisionCard {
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

  build() {
    Column({ space: 6 }) {
      Marquee({ start: true, src: this.promptText(), loop: -1, fromStart: true, step: 6 })
        .fontSize(13)
        .fontColor('#FF333333')
        .width('100%')
      Text(`风险等级：${this.riskText()}`)
        .fontSize(11)
        .fontColor('#FF8A8A8E')
        .width('100%')
    }
    .padding(10)
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}