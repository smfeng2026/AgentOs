import { DecisionOption } from '../model/TaskState';
import { LvProgressCard, LvDecisionView, LvDoneCard } from './LvCards';

/** 预览场景 */
type Scene = 'progress' | 'decision' | 'done';

/** 黑白灰主色 */
const INK = '#FF2B2B2E';
const INK_SOFT = '#FF5F5E5A';
const PAPER = '#FFF2F2F3';

/**
 * UI 预览面板：以本地 mock 数据展示实况窗的三种模式（进度 / 决策 / 完成），
 * 决策按钮可点击，但只在预览内生效，不发送给电脑。用于先行调试 UI，后期移植到实况窗。
 */
@Component
export struct UiPreviewPanel {
  @State scene: Scene = 'progress';
  @State selectedAction: string = '';
  @State selectedLabel: string = '';
  onTemplatePreview: (template: string) => void = () => {};

  private readonly mockTitle: string = '实现登录功能';
  private readonly mockPrompt: string = 'CodeBuddy 请求执行以下操作，是否允许？：Print phone-allow to stdout';
  private readonly mockOptions: DecisionOption[] = [
    { label: '允许', description: '', action: 'allow' },
    { label: '拒绝', description: '', action: 'deny' },
  ];

  build() {
    Column({ space: 12 }) {
      // 场景切换
      Row({ space: 8 }) {
        Button('进度')
          .fontSize(13)
          .height(32)
          .layoutWeight(1)
          .backgroundColor(this.scene === 'progress' ? INK : PAPER)
          .fontColor(this.scene === 'progress' ? Color.White : INK_SOFT)
          .onClick(() => {
            this.scene = 'progress';
          })
        Button('决策')
          .fontSize(13)
          .height(32)
          .layoutWeight(1)
          .backgroundColor(this.scene === 'decision' ? INK : PAPER)
          .fontColor(this.scene === 'decision' ? Color.White : INK_SOFT)
          .onClick(() => {
            this.scene = 'decision';
          })
        Button('完成')
          .fontSize(13)
          .height(32)
          .layoutWeight(1)
          .backgroundColor(this.scene === 'done' ? INK : PAPER)
          .fontColor(this.scene === 'done' ? Color.White : INK_SOFT)
          .onClick(() => {
            this.scene = 'done';
          })
      }
      .width('100%')

      // 卡片预览（与实况窗紧凑样式一致）
      if (this.scene === 'progress') {
        LvProgressCard({
          title: this.mockTitle,
          phaseText: '执行中',
          phaseColor: '#FF185FA5',
          tool: 'Bash',
          stepsText: '已执行 3 步',
          detail: '已完成 Read Index.ets',
          percent: 47,
        })
      } else if (this.scene === 'decision') {
        LvDecisionView({
          prompt: this.mockPrompt,
          risk: '高',
          options: this.mockOptions,
          selectedAction: this.selectedAction,
          onChoose: (opt: DecisionOption) => {
            this.selectedAction = opt.action;
            this.selectedLabel = opt.label;
            this.scene = 'done';
          },
        })
      } else {
        LvDoneCard({
          title: this.mockTitle,
          stepsText: '步骤 5/5',
          note: this.selectedLabel.length > 0
            ? `已选择「${this.selectedLabel}」（仅预览，未发送到电脑）`
            : '本轮执行完成，等待下一步',
        })
      }

      if (this.scene !== 'done') {
        Button('在微信场景预览实况窗')
          .fontSize(13)
          .height(36)
          .width('100%')
          .backgroundColor(INK)
          .onClick(() => this.onTemplatePreview(this.scene))
      }

      Text('预览使用演示数据。')
        .fontSize(11)
        .fontColor('#FF8A8A8E')
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
