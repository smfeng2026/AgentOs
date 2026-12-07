// 模型输入页：展示实际发送给模型的完整内容（system prompt + user JSON）
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { SampleStore } from '../service/SampleStore';
import { Sample } from '../model/Types';
import { compressInput, PROTOCOL_VERSION } from '../service/CompactProtocol';

@Entry
@Component
struct ModelInput {
  @State sampleId: string = '';
  @State userJson: string = '';
  @State pretty: boolean = false;
  private sample: Sample | null = null;

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, string>;
    this.sampleId = params['sampleId'] ?? '';
    this.sample = SampleStore.byId(this.sampleId) ?? null;
    this.refresh();
  }

  refresh(): void {
    if (this.sample !== null) {
      // V5.1：展示真正发送给模型的短键 JSON（不是业务全键 JSON）
      const compact = compressInput(this.sample.model_input);
      this.userJson = this.pretty ? JSON.stringify(compact, null, 2) : JSON.stringify(compact);
    }
  }

  copy(text: string): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      promptAction.showToast({ message: '已复制' });
    });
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
        Text('模型输入')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
      }
      .width('100%')
      .padding(16)

      Text(`以下为实际发送给模型的完整内容：system 提示（V5.1）+ user 短键 JSON（V5.1 协议）。`)
        .fontSize(12)
        .fontColor('#888888')
        .padding({ left: 16, right: 16, bottom: 8 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 6 }) {
            Row() {
              Text('system 提示')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#1A1A1A')
                .layoutWeight(1)
              Button('复制')
                .fontSize(12)
                .height(28)
                .backgroundColor('#F0F0F0')
                .fontColor('#333333')
                .onClick(() => {
                  this.copy(SampleStore.systemPrompt);
                })
            }
            .width('100%')

            Text(SampleStore.systemPrompt)
              .fontSize(12)
              .fontColor('#444444')
              .fontFamily('monospace')
              .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)

          Column({ space: 6 }) {
            Row() {
              Text('user 消息（V5.1 短键 JSON）')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor('#1A1A1A')
                .layoutWeight(1)
              Button(this.pretty ? '紧凑视图' : '展开视图')
                .fontSize(12)
                .height(28)
                .backgroundColor('#F0F0F0')
                .fontColor('#333333')
                .onClick(() => {
                  this.pretty = !this.pretty;
                  this.refresh();
                })
              Button('复制')
                .fontSize(12)
                .height(28)
                .backgroundColor('#F0F0F0')
                .fontColor('#333333')
                .margin({ left: 6 })
                .onClick(() => {
                  this.copy(this.userJson);
                })
            }
            .width('100%')

            Text(this.userJson)
              .fontSize(12)
              .fontColor('#444444')
              .fontFamily('monospace')
              .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)
        }
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}