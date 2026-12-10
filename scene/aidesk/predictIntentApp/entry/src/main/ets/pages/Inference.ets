// 推理页：复用常驻模型服务，流式推理 → 速率/耗时指标 → 意图与证据关联结果
import { router } from '@kit.ArkUI';
import { SampleStore } from '../service/SampleStore';
import { ResultStore } from '../service/ResultStore';
import { InferenceService, InferListener } from '../service/InferenceService';
import { Sample, GoldLabel, GoldIntent, InferStats, InferResult, ChatMsg } from '../model/Types';
import { compressInput } from '../service/CompactProtocol';

@Entry
@Component
struct Inference {
  @State phase: string = 'prepare';
  @State progress: number = 0;
  @State liveText: string = '';
  @State errorMsg: string = '';
  @State stats: InferStats | null = null;
  @State parsed: GoldLabel | null = null;
  @State retries: number = 0;
  @State normalizeCount: number = 0;
  @State demotedCount: number = 0;
  @State failReason: string = '';
  @State sampleId: string = '';
  private sample: Sample | null = null;
  private pendingRun: boolean = false;
  private streamScroller: Scroller = new Scroller();
  private stateCb: () => void = (): void => {
    const st = InferenceService.state;
    if (this.pendingRun) {
      if (st === 'ready') {
        this.pendingRun = false;
        this.doRun();
      } else if (st === 'error') {
        this.pendingRun = false;
        this.phase = 'error';
        this.errorMsg = InferenceService.error;
      } else if (st === 'preparing') {
        this.phase = 'prepare';
        this.progress = InferenceService.progress;
      } else if (st === 'loading') {
        this.phase = 'loading';
      }
    }
  };
  private listener: InferListener = {
    onToken: (text: string): void => {
      if (this.phase !== 'running') {
        this.phase = 'running';
      }
      this.liveText += text;
      setTimeout((): void => {
        this.streamScroller.scrollEdge(Edge.Bottom);
      }, 0);
    },
    onDone: (raw: string, derivedJson: string, parsedJson: string, statsJson: string, retries: number,
      reason: string, normalizeCount: number, demoted: number): void => {
      const st = JSON.parse(statsJson) as InferStats;
      this.stats = st;
      this.parsed = parsedJson !== '' ? JSON.parse(parsedJson) as GoldLabel : null;
      this.retries = retries;
      this.normalizeCount = normalizeCount;
      this.demotedCount = demoted;
      this.failReason = reason;
      const result: InferResult = {
        sampleId: this.sampleId,
        raw: raw,
        derived: derivedJson !== '' ? JSON.parse(derivedJson) as Object : null,
        parsed: this.parsed,
        formatOk: this.parsed !== null,
        retries: retries,
        stats: st,
        reason: reason,
        normalizeCount: normalizeCount,
        demoted: demoted
      };
      ResultStore.set(result);
      InferenceService.recordRun(this.sampleId, st, this.parsed !== null, retries, demoted);
      this.phase = 'done';
    },
    onError: (msg: string): void => {
      this.phase = 'error';
      this.errorMsg = msg;
    }
  };

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, string>;
    this.sampleId = params['sampleId'] ?? '';
    this.sample = SampleStore.byId(this.sampleId) ?? null;
    InferenceService.addStateCb(this.stateCb);
    if (this.sample === null) {
      this.phase = 'error';
      this.errorMsg = '样本不存在';
      return;
    }
    if (InferenceService.state === 'ready') {
      this.doRun();
    } else if (InferenceService.state === 'error') {
      this.phase = 'error';
      this.errorMsg = InferenceService.error;
    } else {
      this.pendingRun = true;
      this.phase = InferenceService.state === 'loading' ? 'loading' : 'prepare';
      this.progress = InferenceService.progress;
    }
  }

  aboutToDisappear(): void {
    InferenceService.removeStateCb(this.stateCb);
    InferenceService.clearListener();
  }

  doRun(): void {
    if (this.sample === null) {
      return;
    }
    this.phase = 'loading';
    this.liveText = '';
    this.stats = null;
    this.parsed = null;
    this.normalizeCount = 0;
    this.demotedCount = 0;
    this.failReason = '';
    this.errorMsg = '';
    // V5.1：输入压缩为短键 JSON（win/ev/id/t/app/act/c），与训练侧转换器同一算法
    const compact = compressInput(this.sample.model_input);
    const messages: ChatMsg[] = [
      { role: 'system', content: SampleStore.systemPrompt },
      { role: 'user', content: JSON.stringify(compact) }
    ];
    InferenceService.run(JSON.stringify(messages), this.sample.model_input, this.listener);
  }

  speed(tokens: number, us: number): string {
    if (us <= 0 || tokens <= 0) {
      return '—';
    }
    return (tokens / (us / 1e6)).toFixed(1);
  }

  kvPathLabel(path: string): string {
    if (path === 'delta') {
      return '增量复用';
    }
    if (path === 'warm-full') {
      return '首条全量';
    }
    if (path === 'relayout-full') {
      return '重排全量';
    }
    if (path === 'guard-fallback') {
      return '守卫降级';
    }
    return '未启用';
  }

  ms(us: number): string {
    return (us / 1000).toFixed(0);
  }

  sec(us: number): string {
    return (us / 1e6).toFixed(2);
  }

  @Builder
  MetricCell(label: string, value: string) {
    Column({ space: 2 }) {
      Text(value)
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor('#0A59F7')
      Text(label)
        .fontSize(11)
        .fontColor('#888888')
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  EvidenceChips(ids: string[], color: string, bg: string) {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(ids, (id: string) => {
        Text(id)
          .fontSize(11)
          .fontColor(color)
          .backgroundColor(bg)
          .borderRadius(4)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .margin({ right: 4, bottom: 4 })
      }, (id: string) => id)
    }
    .width('100%')
  }

  @Builder
  IntentCard(it: GoldIntent) {
    Column({ space: 8 }) {
      Row() {
        Text(it.intent_name)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#1A1A1A')
          .layoutWeight(1)
        Text(it.confidence_level)
          .fontSize(11)
          .fontColor(it.confidence_level === 'high' ? '#00B578' : '#B25E00')
      }
      .width('100%')

      Row({ space: 6 }) {
        Text(it.category).fontSize(11).fontColor('#0A59F7').backgroundColor('#E8F0FE')
          .borderRadius(4).padding({ left: 6, right: 6, top: 2, bottom: 2 })
        Text('目的: ' + it.purpose).fontSize(11).fontColor('#666666').backgroundColor('#F0F0F0')
          .borderRadius(4).padding({ left: 6, right: 6, top: 2, bottom: 2 })
        Text(it.status).fontSize(11).fontColor('#666666').backgroundColor('#F0F0F0')
          .borderRadius(4).padding({ left: 6, right: 6, top: 2, bottom: 2 })
      }

      if (it.supporting_event_ids.length > 0) {
        Text('直接证据').fontSize(12).fontColor('#00B578')
        this.EvidenceChips(it.supporting_event_ids, '#00B578', '#E6F7EF')
      }
      if (it.related_interest_event_ids.length > 0) {
        Text('关联兴趣').fontSize(12).fontColor('#0A59F7')
        this.EvidenceChips(it.related_interest_event_ids, '#0A59F7', '#E8F0FE')
      }
      if (it.contradicting_event_ids.length > 0) {
        Text('反向证据').fontSize(12).fontColor('#E64340')
        this.EvidenceChips(it.contradicting_event_ids, '#E64340', '#FDECEC')
      }
      ForEach(it.confirmed_facts, (f: Record<string, Object>) => {
        Text('✓ ' + String(f['fact']))
          .fontSize(12)
          .fontColor('#444444')
      }, (f: Record<string, Object>, idx: number) => idx.toString())
      if (it.unknown_information.length > 0) {
        Text('未知: ' + it.unknown_information.join('；'))
          .fontSize(12)
          .fontColor('#999999')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(14)
    .backgroundColor(Color.White)
    .borderRadius(12)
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
        Text('推理')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
        if (this.phase === 'done') {
          Button('完整输出')
            .fontSize(13)
            .height(32)
            .backgroundColor('#F0F0F0')
            .fontColor('#333333')
            .onClick(() => {
              router.pushUrl({ url: 'pages/FullOutput', params: { sampleId: this.sampleId } });
            })
        }
      }
      .width('100%')
      .padding(16)

      Scroll() {
        Column({ space: 12 }) {
          if (this.phase === 'prepare') {
            Column({ space: 10 }) {
              Text(`准备模型文件 ${(this.progress * 100).toFixed(0)}%`)
                .fontSize(14)
                .fontColor('#666666')
              Progress({ value: this.progress * 100, total: 100, type: ProgressType.Linear })
                .width('80%')
              Text('首次运行需将约 175MB 权重复制到应用沙箱').fontSize(12).fontColor('#999999')
            }
            .width('100%')
            .padding(20)
          } else if (this.phase === 'loading') {
            Column({ space: 10 }) {
              LoadingProgress().width(40).height(40)
              Text('Prefill…').fontSize(14).fontColor('#666666')
            }
            .width('100%')
            .padding(20)
          } else if (this.phase === 'error') {
            Text(this.errorMsg).fontSize(14).fontColor('#E64340').padding(16)
            Button('重试')
              .onClick(() => {
                if (InferenceService.state === 'error' || InferenceService.state === 'idle') {
                  this.pendingRun = true;
                  this.phase = 'prepare';
                  InferenceService.retry();
                } else {
                  this.doRun();
                }
              })
          } else {
            if (this.stats !== null) {
              Column({ space: 10 }) {
                Row() {
                  this.MetricCell('输入 tokens', this.stats.prompt_len.toString())
                  this.MetricCell('输出 tokens', this.stats.gen_seq_len.toString())
                  this.MetricCell('总耗时 s', this.sec(this.stats.total_us))
                }
                .width('100%')

                Row() {
                  this.MetricCell('Prefill tok/s', this.speed(this.stats.prefill_len, this.stats.prefill_us))
                  this.MetricCell('Decode tok/s', this.speed(Math.max(0, this.stats.gen_seq_len - 1), this.stats.decode_us))
                  this.MetricCell('首 token ms', this.ms(this.stats.ttfa_us))
                }
                .width('100%')

                Row() {
                  Text(`实际 prefill ${this.stats.prefill_len} / 共 ${this.stats.prompt_len} tok`)
                    .fontSize(11)
                    .fontColor('#888888')
                    .layoutWeight(1)
                  Text(this.stats.kv_path === 'off'
                    ? 'KV复用 关（未启用）'
                    : (this.stats.kv_active
                      ? `KV复用 常驻${this.stats.kv_system_tokens}tok · ${this.kvPathLabel(this.stats.kv_path)}`
                      : `KV复用 降级${this.stats.kv_fallback !== '' ? '（' + this.stats.kv_fallback + '）' : ''}`))
                    .fontSize(11)
                    .fontColor(this.stats.kv_active && this.stats.kv_path === 'delta' ? '#00B578' : '#888888')
                }
                .width('100%')

                if (this.retries > 0) {
                  Text('⚠ 首试输出不合法，已用 repetition_penalty 1.1 定向重试')
                    .fontSize(12)
                    .fontColor('#B25E00')
                }
                if (this.normalizeCount > 0) {
                  Text(`协议还原归一 ${this.normalizeCount} 处（去重/多关系取强，已计数）`)
                    .fontSize(12)
                    .fontColor('#888888')
                }
                if (this.demotedCount > 0) {
                  Text(`证据-action 降级 ${this.demotedCount} 处（搜索/浏览类 supporting→related_interest，已计数）`)
                    .fontSize(12)
                    .fontColor('#888888')
                }
              }
              .width('100%')
              .padding(14)
              .backgroundColor(Color.White)
              .borderRadius(12)

              Column({ space: 8 }) {
                Text('仅推理（线程级 CPU + 推理窗内存，剥离 App 运行时）')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#1A1A1A')
                Row() {
                  this.MetricCell('推理 CPU', this.stats.infer_cpu_pct.toFixed(0) + '%')
                  this.MetricCell('内存净增', (this.stats.mem_delta_kb / 1024).toFixed(0) + 'MB')
                  this.MetricCell('推理窗峰值', (this.stats.rss_peak_kb / 1024).toFixed(0) + 'MB')
                }
                .width('100%')
                Text(`推理前基线 ${(this.stats.rss_before_kb / 1024).toFixed(0)}MB · 权重文件映射 ${(this.stats.weight_rss_kb / 1024).toFixed(0)}MB（0=匿名内存）`)
                  .fontSize(11)
                  .fontColor('#888888')
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(14)
              .backgroundColor(Color.White)
              .borderRadius(12)
            }

            if (this.phase === 'running') {
              Column({ space: 6 }) {
                Row() {
                  Text('生成中…')
                    .fontSize(13)
                    .fontColor('#0A59F7')
                    .layoutWeight(1)
                  Text(`${this.liveText.length} 字符`)
                    .fontSize(11)
                    .fontColor('#999999')
                }
                .width('100%')
                Scroll(this.streamScroller) {
                  Text(this.liveText)
                    .fontSize(11)
                    .fontColor('#666666')
                    .fontFamily('monospace')
                    .width('100%')
                }
                .height(300)
                .width('100%')
                .scrollBar(BarState.Auto)
                .align(Alignment.Top)
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              .padding(14)
              .backgroundColor(Color.White)
              .borderRadius(12)
            }

            if (this.phase === 'done') {
              if (this.parsed === null) {
                Text('输出未通过结构校验，可查看完整输出排查').fontSize(14).fontColor('#E64340').padding({ left: 14, right: 14, top: 14 })
                if (this.failReason !== '') {
                  Text(this.failReason).fontSize(12).fontColor('#999999').padding({ left: 14, right: 14, bottom: 14 })
                }
              } else {
                Text(`识别到 ${this.parsed.intents.length} 个意图`)
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#1A1A1A')
                ForEach(this.parsed.intents, (it: GoldIntent) => {
                  this.IntentCard(it)
                }, (it: GoldIntent) => it.intent_id)
              }
              Row({ space: 12 }) {
                Button('查看完整输出')
                  .layoutWeight(1)
                  .height(42)
                  .backgroundColor('#0A59F7')
                  .onClick(() => {
                    router.pushUrl({ url: 'pages/FullOutput', params: { sampleId: this.sampleId } });
                  })
                Button('重新推理')
                  .layoutWeight(1)
                  .height(42)
                  .backgroundColor('#F0F0F0')
                  .fontColor('#333333')
                  .onClick(() => {
                    this.doRun();
                  })
              }
              .width('100%')
            }
          }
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