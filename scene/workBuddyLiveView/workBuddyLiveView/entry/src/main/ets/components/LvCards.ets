import { DecisionOption } from '../model/TaskState';

/**
 * 实况窗紧凑卡片组件（与通知中心实况窗的视觉一致：小尺寸、横排按钮、半透明按钮）。
 * 预览面板（UiPreviewPanel）使用；后期移植到实况窗自定义扩展区时复用同一套样式，保证长得一样。
 */

/** 进度条主题色 */
export const LV_ACCENT = '#FF1FBF9A';
/** 进度条底色 */
export const LV_TRACK = '#FFE8F5F0';
/** 完成态绿色 */
export const LV_DONE = '#FF3B6D11';

/** 按钮常态背景：半透明深 tint */
@Styles
function lvBtnNormal() {
  .backgroundColor('#1A000000')
}

/** 按钮按压态：加深一档 */
@Styles
function lvBtnPressed() {
  .backgroundColor('#33000000')
}

/** 卡片外框：白底、圆角、紧凑内边距 */
@Styles
function lvCardFrame() {
  .padding(10)
  .backgroundColor('#FFFFFFFF')
  .borderRadius(12)
}

/**
 * 任务进度卡：标题 + 阶段/工具/步数 + 详情 + 进度条。
 * 对应实况窗的 PROGRESS 布局。
 */
@Component
export struct LvProgressCard {
  title: string = '';
  phaseText: string = '';
  phaseColor: string = '#FF185FA5';
  tool: string = '';
  stepsText: string = '';
  detail: string = '';
  percent: number = 0;

  build() {
    Column({ space: 6 }) {
      Text(this.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FF2B2B2E')
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 6 }) {
        Text(this.phaseText)
          .fontSize(12)
          .fontColor(this.phaseColor)
        if (this.tool.length > 0) {
          Text(`工具：${this.tool}`)
            .fontSize(11)
            .fontColor('#FF5F5E5A')
        }
        Blank()
        Text(this.stepsText)
          .fontSize(11)
          .fontColor('#FF5F5E5A')
      }
      .width('100%')
      Text(this.detail)
        .fontSize(12)
        .fontColor('#FF444441')
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Progress({ value: this.percent, total: 100, type: ProgressType.Linear })
        .width('100%')
        .height(4)
        .color(LV_ACCENT)
        .backgroundColor(LV_TRACK)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .lvCardFrame()
  }
}

/**
 * 决策卡：标题「需要你的决定」+ 风险 + 问题（滚动）+ 横排选项按钮。
 * 按钮是真实可点的（预览/扩展区都复用），选中项高亮为主题色。
 */
@Component
export struct LvDecisionView {
  title: string = '需要你的决定';
  prompt: string = '';
  risk: string = '';
  options: DecisionOption[] = [];
  selectedAction: string = '';
  onChoose: (opt: DecisionOption) => void = () => {
  };

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.title)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FF2B2B2E')
        Blank()
        if (this.risk.length > 0) {
          Text(`风险 ${this.risk}`)
            .fontSize(11)
            .fontColor('#FF8A8A8E')
        }
      }
      .width('100%')
      Text(this.prompt)
        .fontSize(13)
        .fontColor('#FF333333')
        .width('100%')
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 8 }) {
        ForEach(this.options, (opt: DecisionOption) => {
          Button(opt.label)
            .height(26)
            .fontSize(11)
            .layoutWeight(1)
            .fontColor(this.selectedAction === opt.action ? LV_ACCENT : '#FF333333')
            .stateStyles({ normal: lvBtnNormal, pressed: lvBtnPressed })
            .onClick(() => this.onChoose(opt))
        }, (opt: DecisionOption) => opt.action)
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .lvCardFrame()
  }
}

/**
 * 任务完成卡：标题 + 已完成 + 步骤 N/N + 满进度条。
 * 决策提交后也复用此卡片展示结果。
 */
@Component
export struct LvDoneCard {
  title: string = '';
  stepsText: string = '';
  note: string = '';

  build() {
    Column({ space: 6 }) {
      Text(this.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FF2B2B2E')
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row({ space: 6 }) {
        Text('已完成')
          .fontSize(12)
          .fontColor(LV_DONE)
        Blank()
        Text(this.stepsText)
          .fontSize(11)
          .fontColor('#FF5F5E5A')
      }
      .width('100%')
      Progress({ value: 100, total: 100, type: ProgressType.Linear })
        .width('100%')
        .height(4)
        .color(LV_ACCENT)
        .backgroundColor(LV_TRACK)
      if (this.note.length > 0) {
        Text(this.note)
          .fontSize(11)
          .fontColor('#FF8A8A8E')
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .lvCardFrame()
  }
}
