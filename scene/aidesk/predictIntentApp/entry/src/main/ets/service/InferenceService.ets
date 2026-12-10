// 应用级常驻推理服务：启动预热模型，推理页复用，退后台释放
import { worker, MessageEvents, ErrorEvent } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ensureModel, modelDir } from './ModelFiles';
import { WorkerDoneMsg, KvInfo, InferStats } from '../model/Types';

export interface InferListener {
  onToken: (text: string) => void;
  onDone: (raw: string, derivedJson: string, parsedJson: string, statsJson: string, retries: number,
    reason: string, normalizeCount: number, demoted: number) => void;
  onError: (msg: string) => void;
}

class InferenceServiceClass {
  state: string = 'idle'; // idle | preparing | loading | ready | error
  progress: number = 0;
  error: string = '';
  // KV 复用：默认关闭。实测端到端仅 ~1% 收益且输出不保证一致（见 docs/prefixKV缓存评测报告.md）。
  // 开关保留，引擎层修好后可再开。改动需重新加载模型（MNN 在 load 时固定 attention hint）。
  reuseKv: boolean = false;
  kv: KvInfo = { enabled: false, active: false, warmed: false, systemTokens: 0, fallback: '' };
  private wk: worker.ThreadWorker | null = null;
  private listener: InferListener | null = null;
  private stateCbs: Array<() => void> = [];
  private ctx: common.Context | null = null;
  private warming: boolean = false;

  addStateCb(cb: () => void): void {
    this.stateCbs.push(cb);
  }

  removeStateCb(cb: () => void): void {
    const i = this.stateCbs.indexOf(cb);
    if (i >= 0) {
      this.stateCbs.splice(i, 1);
    }
  }

  private notify(): void {
    for (const cb of this.stateCbs) {
      cb();
    }
  }

  async warmup(ctx: common.Context): Promise<void> {
    if (this.warming || this.state === 'ready' || this.state === 'loading' || this.state === 'preparing') {
      return;
    }
    this.warming = true;
    this.ctx = ctx;
    this.state = 'preparing';
    this.progress = 0;
    this.error = '';
    this.notify();
    try {
      await ensureModel(ctx, (done: number, total: number): void => {
        this.progress = total > 0 ? done / total : 0;
        this.notify();
      });
    } catch (e) {
      this.state = 'error';
      this.error = '模型文件准备失败: ' + String(e);
      this.warming = false;
      this.notify();
      return;
    }
    this.state = 'loading';
    this.notify();
    this.wk = new worker.ThreadWorker('entry/ets/workers/InferenceWorker.ets');
    this.wk.onmessage = (e: MessageEvents): void => {
      this.handle(e.data as WorkerDoneMsg);
    };
    this.wk.onerror = (e: ErrorEvent): void => {
      this.state = 'error';
      this.error = 'worker 错误: ' + e.message;
      this.warming = false;
      this.notify();
    };
    this.wk.postMessage({
      cmd: 'load', modelDir: modelDir(ctx), reuseKv: this.reuseKv,
      messages: '', modelInputJson: '', maxTokens: 0, repetitionPenalty: 1.0
    });
  }

  retry(): void {
    this.release();
    if (this.ctx !== null) {
      this.warmup(this.ctx);
    }
  }

  private handle(msg: WorkerDoneMsg): void {
    if (msg.type === 'loaded') {
      this.warming = false;
      if (msg.message === '') {
        this.state = 'ready';
        if (msg.text !== '') {
          this.kv = JSON.parse(msg.text) as KvInfo;
        }
      } else {
        this.state = 'error';
        this.error = msg.message;
      }
      this.notify();
    } else if (msg.type === 'token') {
      if (this.listener !== null) {
        this.listener.onToken(msg.text);
      }
    } else if (msg.type === 'done') {
      if (this.listener !== null) {
        this.listener.onDone(msg.raw, msg.derivedJson, msg.parsedJson, msg.statsJson, msg.retries,
          msg.reason, msg.normalizeCount, msg.demoted);
      }
    } else if (msg.type === 'error') {
      if (this.listener !== null) {
        this.listener.onError(msg.message);
      } else {
        this.state = 'error';
        this.error = msg.message;
        this.notify();
      }
    }
  }

  run(messages: string, modelInput: Object, listener: InferListener): void {
    this.listener = listener;
    if (this.wk === null || this.state !== 'ready') {
      listener.onError('模型未就绪');
      return;
    }
    this.wk.postMessage({
      cmd: 'run',
      modelDir: this.ctx !== null ? modelDir(this.ctx) : '',
      reuseKv: this.reuseKv,
      messages: messages,
      modelInputJson: JSON.stringify(modelInput),
      maxTokens: 800,           // V5 输出上限：gold max ~620 tok
      repetitionPenalty: 1.0    // 首试无惩罚；守卫重试由 worker 内 rp1.1 处理
    });
  }

  /** 切换 KV 复用后必须重新加载模型（attention hint 在 load 时固定）。 */
  setReuseKv(on: boolean): void {
    if (this.reuseKv === on) {
      return;
    }
    this.reuseKv = on;
    this.release();
    if (this.ctx !== null) {
      this.warmup(this.ctx);
    }
  }

  clearListener(): void {
    this.listener = null;
  }

  /** 把每次推理的完整参数追加到沙箱 JSONL，供 hdc 拉取做 KV A/B 对比。 */
  recordRun(sampleId: string, stats: InferStats, formatOk: boolean, retries: number, demoted: number): void {
    if (this.ctx === null) {
      return;
    }
    try {
      const path = this.ctx.filesDir + '/kv_ab_runs.jsonl';
      const rec: Record<string, Object> = {
        'ts': new Date().toISOString(),
        'sample_id': sampleId,
        'reuse_requested': this.reuseKv,
        'kv_active': stats.kv_active,
        'kv_path': stats.kv_path,
        'kv_mode': stats.kv_mode,
        'kv_system_tokens': stats.kv_system_tokens,
        'kv_fallback': stats.kv_fallback,
        'prompt_len': stats.prompt_len,
        'prefill_len': stats.prefill_len,
        'gen_seq_len': stats.gen_seq_len,
        'prefill_us': stats.prefill_us,
        'ttfa_us': stats.ttfa_us,
        'decode_us': stats.decode_us,
        'total_us': stats.total_us,
        'format_ok': formatOk,
        'retries': retries,
        'demoted': demoted,
        'infer_cpu_pct': stats.infer_cpu_pct,
        'rss_before_kb': stats.rss_before_kb,
        'rss_peak_kb': stats.rss_peak_kb,
        'mem_delta_kb': stats.mem_delta_kb,
        'weight_rss_kb': stats.weight_rss_kb
      };
      const line = JSON.stringify(rec) + '\n';
      const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.APPEND);
      fs.writeSync(f.fd, line);
      fs.closeSync(f);
    } catch (e) {
      // 落盘失败不影响推理
    }
  }

  release(): void {
    if (this.wk !== null) {
      this.wk.terminate();
      this.wk = null;
    }
    this.state = 'idle';
    this.listener = null;
    this.warming = false;
    this.notify();
  }
}

export const InferenceService = new InferenceServiceClass();