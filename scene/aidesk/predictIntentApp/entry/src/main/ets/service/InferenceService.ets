// 应用级常驻推理服务：启动预热模型，推理页复用，退后台释放
import { worker, MessageEvents, ErrorEvent } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { ensureModel, modelDir } from './ModelFiles';
import { WorkerDoneMsg } from '../model/Types';

export interface InferListener {
  onToken: (text: string) => void;
  onDone: (raw: string, derivedJson: string, parsedJson: string, statsJson: string, retries: number,
    reason: string, normalizeCount: number) => void;
  onError: (msg: string) => void;
}

class InferenceServiceClass {
  state: string = 'idle'; // idle | preparing | loading | ready | error
  progress: number = 0;
  error: string = '';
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
    this.wk.postMessage({ cmd: 'load', modelDir: modelDir(ctx), messages: '', maxTokens: 0 });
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
          msg.reason, msg.normalizeCount);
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
      messages: messages,
      modelInputJson: JSON.stringify(modelInput),
      maxTokens: 800,           // V5 输出上限：gold max ~620 tok
      repetitionPenalty: 1.0    // 首试无惩罚；守卫重试由 worker 内 rp1.1 处理
    });
  }

  clearListener(): void {
    this.listener = null;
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