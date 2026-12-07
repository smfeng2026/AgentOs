// 完整输出页：原始输出 / 协议派生输出 / 还原后结构化结果 三视图，支持复制
import { router } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { ResultStore } from '../service/ResultStore';

@Entry
@Component
struct FullOutput {
  @State tab: number = 0;
  @State content: string = '';

  private tabs: string[] = ['原始输出', '协议派生', '结构化结果'];

  aboutToAppear(): void {
    this.refresh();
  }

  refresh(): void {
    const res = ResultStore.last;
    if (this.tab === 0) {
      this.content = res !== null ? res.raw : '（无推理结果）';
    } else if (this.tab === 1) {
      this.content = res !== null && res.derived !== null
        ? JSON.stringify(res.derived, null, 2) : '（未解析出 V5.1 派生对象）';
    } else {
      this.content = res !== null && res.parsed !== null
        ? JSON.stringify(res.parsed, null, 2) : '（输出未通过结构校验，无法还原）';
    }
  }

  copy(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.content);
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
        Text('完整输出')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
        Button('复制')
          .fontSize(13)
          .height(32)
          .backgroundColor('#F0F0F0')
          .fontColor('#333333')
          .onClick(() => {
            this.copy();
          })
      }
      .width('100%')
      .padding(16)

      Row({ space: 6 }) {
        ForEach(this.tabs, (label: string, idx: number) => {
          Button(label)
            .fontSize(12)
            .height(32)
            .layoutWeight(1)
            .backgroundColor(this.tab === idx ? '#0A59F7' : '#F0F0F0')
            .fontColor(this.tab === idx ? Color.White : '#333333')
            .onClick(() => {
              this.tab = idx;
              this.refresh();
            })
        }, (label: string) => label)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 8 })

      Scroll() {
        Text(this.content)
          .fontSize(12)
          .fontColor('#333333')
          .fontFamily('monospace')
          .width('100%')
          .padding(14)
          .backgroundColor(Color.White)
          .borderRadius(12)
          .copyOption(CopyOptions.LocalDevice)
      }
      .layoutWeight(1)
      .padding({ left: 16, right: 16, bottom: 16 })
      .scrollBar(BarState.Auto)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}