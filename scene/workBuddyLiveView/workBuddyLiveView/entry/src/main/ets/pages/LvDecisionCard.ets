/**
 * 实况窗自定义扩展区决策卡页面：由 WbCardExtension.onRender 通过 CardInfo.storage 注入数据，
 * 数据经 UIContext.getSharedLocalStorage() 读取。
 *
 * 重要：通知中心的自定义扩展区是**快照渲染**（桌面侧 LiveCardOtherCustomView 是截图 + 不接收点击），
 * 所以这里只负责「问题 + 风险」的展示，不要放按钮——决策按钮由桌面侧按
 * WbLiveView 下发的 CustomLayout.abilityParameters.optionsJson 渲染在卡片底部。
 *
 * 紧凑布局：头部「待决策 + 风险」；问题正常换行显示（实况窗扩展区是静态快照，不支持 Marquee 滚动）。
 * 扩展区可用尺寸固定为 304 × 72vp，内容需在该范围内排布。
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

  private isDark(): boolean {
    const s = this.shared();
    const mode = s ? s.get<string>('colorMode') : undefined;
    return mode === 'dark';
  }

  /** 风险等级配色：低=绿 中=橙 高=红 */
  private riskColor(): string {
    const risk = this.riskText();
    if (risk === '高') {
      return '#FFE84026';
    }
    if (risk === '低') {
      return '#FF1FBF9A';
    }
    return '#FFFF8A00';
  }

  private promptColor(): string {
    return this.isDark() ? '#FFE6FFFFFF' : '#FF333333';
  }

  private minorColor(): string {
    return this.isDark() ? '#B3FFFFFF' : '#FF888780';
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Circle({ width: 6, height: 6 })
          .fill(this.riskColor())
        Text(`风险 ${this.riskText()}`)
          .fontSize(11)
          .fontColor(this.minorColor())
        Blank()
        Text('待决策')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FF1FBF9A')
      }
      .width('100%')

      Text(this.promptText())
        .fontSize(13)
        .fontColor(this.promptColor())
        .width('100%')
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: 4, bottom: 4 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Start)
  }
}
