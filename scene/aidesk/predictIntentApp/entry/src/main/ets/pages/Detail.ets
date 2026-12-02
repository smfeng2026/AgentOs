// 样本详情页：查看完整输入（窗口 + 30 条事件），点击开始推理
import { router } from '@kit.ArkUI';
import { SampleStore } from '../service/SampleStore';
import { Sample, SampleEvent } from '../model/Types';

@Entry
@Component
struct Detail {
  @State sample: Sample | null = null;
  @State sampleId: string = '';

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, string>;
    this.sampleId = params['sampleId'] ?? '';
    this.sample = SampleStore.byId(this.sampleId) ?? null;
  }

  fmtTime(ts: string): string {
    return ts.length >= 16 ? ts.substring(11, 16) : ts;
  }

  build() {
    Column() {
      Row() {
        Text('←')
          .fontSize(22)
          .fontColor('#0A59F7')
          .padding({ right: 12 })
          .onClick(() => {
            router.back();
          })
        Text('样本输入')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
      }
      .width('100%')
      .padding(16)

      if (this.sample === null) {
        Text('样本不存在').fontSize(14).fontColor('#999999').margin({ top: 40 })
      } else {
        Scroll() {
          Column({ space: 12 }) {
            Column({ space: 6 }) {
              Text(this.sample.title)
                .fontSize(17)
                .fontWeight(FontWeight.Medium)
                .fontColor('#1A1A1A')
              Row({ space: 8 }) {
                Text(this.sample.category_zh).fontSize(12).fontColor('#0A59F7')
                Text(this.sample.difficulty_zh).fontSize(12).fontColor('#666666')
                Text(this.sample.sample_id).fontSize(11).fontColor('#BBBBBB')
              }
              Text(`窗口：${this.sample.window.start} ~ ${this.sample.window.end}`)
                .fontSize(12)
                .fontColor('#666666')
              Text(`共 ${this.sample.event_count} 条事件`)
                .fontSize(12)
                .fontColor('#666666')
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(14)
            .backgroundColor(Color.White)
            .borderRadius(12)

            ForEach(this.sample.model_input.events, (ev: SampleEvent, idx: number) => {
              Column({ space: 6 }) {
                Row() {
                  Text(ev.event_id)
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#0A59F7')
                  Text(this.fmtTime(ev.timestamp))
                    .fontSize(12)
                    .fontColor('#999999')
                    .margin({ left: 8 })
                  Blank()
                  Text(ev.app)
                    .fontSize(11)
                    .fontColor('#666666')
                    .backgroundColor('#F0F0F0')
                    .borderRadius(4)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  Text(ev.action)
                    .fontSize(11)
                    .fontColor('#B25E00')
                    .backgroundColor('#FFF3E0')
                    .borderRadius(4)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                    .margin({ left: 6 })
                }
                .width('100%')

                Text(JSON.stringify(ev.content, null, 2))
                  .fontSize(12)
                  .fontColor('#444444')
                  .fontFamily('monospace')
                  .width('100%')
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(12)
              .backgroundColor(Color.White)
              .borderRadius(10)
            }, (ev: SampleEvent) => ev.event_id)
          }
          .padding({ left: 16, right: 16, bottom: 16 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)

        Row({ space: 12 }) {
          Button('查看模型输入')
            .layoutWeight(1)
            .height(46)
            .fontSize(15)
            .backgroundColor('#F0F0F0')
            .fontColor('#333333')
            .onClick(() => {
              router.pushUrl({ url: 'pages/ModelInput', params: { sampleId: this.sampleId } });
            })
          Button('开始推理')
            .layoutWeight(1)
            .height(46)
            .fontSize(15)
            .onClick(() => {
              router.pushUrl({ url: 'pages/Inference', params: { sampleId: this.sampleId } });
            })
        }
        .width('90%')
        .margin({ top: 8, bottom: 16 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}