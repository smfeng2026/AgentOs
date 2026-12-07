// 首页：场景筛选 + 样本列表（48 条，12 类 × 4）+ 模型预热状态
import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { SampleStore } from '../service/SampleStore';
import { InferenceService } from '../service/InferenceService';
import { Sample } from '../model/Types';

@Entry
@Component
struct Index {
  @State filter: string = '';
  @State ready: boolean = false;
  @State samples: Sample[] = [];
  @State modelState: string = 'idle';
  @State modelProgress: number = 0;
  @State modelError: string = '';
  @State kvOn: boolean = false;
  private stateCb: () => void = (): void => {
    this.modelState = InferenceService.state;
    this.modelProgress = InferenceService.progress;
    this.modelError = InferenceService.error;
    this.kvOn = InferenceService.reuseKv;
  };

  async aboutToAppear(): Promise<void> {
    const ctx = getContext(this) as common.Context;
    await SampleStore.load(ctx);
    this.samples = SampleStore.samples;
    this.ready = true;
    InferenceService.addStateCb(this.stateCb);
    this.stateCb();
    InferenceService.warmup(ctx);
  }

  aboutToDisappear(): void {
    InferenceService.removeStateCb(this.stateCb);
  }

  filtered(): Sample[] {
    if (this.filter === '') {
      return this.samples;
    }
    return this.samples.filter((s: Sample): boolean => s.category === this.filter);
  }

  statusText(): string {
    if (this.modelState === 'preparing') {
      return `准备模型文件 ${(this.modelProgress * 100).toFixed(0)}%`;
    }
    if (this.modelState === 'loading') {
      return '加载模型中…';
    }
    if (this.modelState === 'ready') {
      return '模型已就绪';
    }
    if (this.modelState === 'error') {
      return '模型加载失败，点击重试';
    }
    return '模型初始化…';
  }

  build() {
    Column() {
      Column() {
        Text('意图推理评测')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor('#1A1A1A')
        Text('MNN-Pocket-0.3B · SFT v4.3 QAT · MNN INT4 · 端侧推理')
          .fontSize(12)
          .fontColor('#888888')
          .margin({ top: 4 })
        Row() {
          Circle()
            .width(8)
            .height(8)
            .fill(this.modelState === 'ready' ? '#00B578' :
              (this.modelState === 'error' ? '#E64340' : '#F5A623'))
          Text(this.statusText())
            .fontSize(12)
            .fontColor(this.modelState === 'error' ? '#E64340' : '#666666')
            .margin({ left: 6 })
          Blank()
          // 引擎开关：KV 复用（切换会重新加载模型，用于 A/B 对比 prefill 耗时与输出一致性）
          Text(`KV复用 ${this.kvOn ? '开' : '关'}`)
            .fontSize(11)
            .fontColor(this.kvOn ? '#00B578' : '#B25E00')
            .backgroundColor(this.kvOn ? '#E6F7EF' : '#FFF3E0')
            .borderRadius(4)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .onClick(() => {
              InferenceService.setReuseKv(!this.kvOn);
            })
        }
        .margin({ top: 6 })
        .onClick(() => {
          if (this.modelState === 'error') {
            InferenceService.retry();
          }
        })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 })

      Scroll() {
        Row({ space: 8 }) {
          ForEach(SampleStore.categoryList(), (cat: string) => {
            Button(SampleStore.categories[cat])
              .fontSize(13)
              .height(32)
              .backgroundColor(this.filter === cat ? '#0A59F7' : '#F0F0F0')
              .fontColor(this.filter === cat ? Color.White : '#333333')
              .onClick(() => {
                this.filter = this.filter === cat ? '' : cat;
              })
          }, (cat: string) => cat)
        }
        .padding({ left: 16, right: 16 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .margin({ bottom: 8 })

      if (!this.ready) {
        LoadingProgress().width(48).height(48).margin({ top: 60 })
      } else {
        List({ space: 10 }) {
          ForEach(this.filtered(), (s: Sample) => {
            ListItem() {
              Column() {
                Row() {
                  Text(s.title)
                    .fontSize(16)
                    .fontWeight(FontWeight.Medium)
                    .fontColor('#1A1A1A')
                    .layoutWeight(1)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(s.category_zh)
                    .fontSize(11)
                    .fontColor('#0A59F7')
                    .backgroundColor('#E8F0FE')
                    .borderRadius(4)
                    .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                }
                .width('100%')

                Row({ space: 12 }) {
                  Text(s.difficulty_zh)
                    .fontSize(12)
                    .fontColor('#666666')
                  Text(`${s.event_count} 事件`)
                    .fontSize(12)
                    .fontColor('#666666')
                  Text(s.split === 'challenge_test' ? '挑战集' : '测试集')
                    .fontSize(12)
                    .fontColor(s.split === 'challenge_test' ? '#E64340' : '#999999')
                }
                .width('100%')
                .margin({ top: 8 })

                Text(s.sample_id)
                  .fontSize(11)
                  .fontColor('#BBBBBB')
                  .margin({ top: 6 })
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(14)
              .backgroundColor(Color.White)
              .borderRadius(12)
              .onClick(() => {
                router.pushUrl({ url: 'pages/Detail', params: { sampleId: s.sample_id } });
              })
            }
          }, (s: Sample) => s.sample_id)
        }
        .layoutWeight(1)
        .padding({ left: 16, right: 16 })
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}