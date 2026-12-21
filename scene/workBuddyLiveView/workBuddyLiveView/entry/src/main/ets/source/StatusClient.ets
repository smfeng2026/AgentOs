import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TaskState, parseTaskState } from '../model/TaskState';

const DOMAIN = 0x0001;
const TAG = 'WbStatusClient';

/** 轮询结果：有状态变化 / 空闲 / 出错 / 无变化 */
enum PollResult {
  CHANGED = 'changed',
  IDLE = 'idle',
  ERROR = 'error',
  SAME = 'same',
}

/** 真实状态源：轮询电脑侧 wb-live-agent 的 /status 接口 */
export class StatusClient {
  private readonly callback: (state: TaskState) => void;
  /** agent 报告没有活跃会话时的回调，用于关闭实况窗 */
  private readonly onIdle: () => void;
  /** 连接失败 / 数据异常时的回调，用于在界面上提示 */
  private readonly onError: (message: string) => void;
  private readonly baseUrl: string;
  private readonly intervalMs: number;
  private timerId: number = -1;
  private running: boolean = false;
  private inFlight: boolean = false;
  private lastSessionId: string = '';
  private lastPhase: string = '';
  private lastDetail: string = '';
  private lastEventAt: number = 0;
  private lastError: string = '';

  constructor(baseUrl: string, callback: (state: TaskState) => void, onIdle: () => void,
    onError: (message: string) => void, intervalMs: number = 2000) {
    let url = baseUrl.trim().replace(/\/+$/, '');
    // 用户误把新地址粘贴在旧地址后面时（两段之间可能没有空格），取最后一段 http(s):// 开头的地址
    const matches = url.match(/https?:\/\/(?:(?!https?:\/\/)[^\s])+/g);
    if (matches !== null && matches.length > 1) {
      url = matches[matches.length - 1];
    }
    if (url.endsWith('/status')) {
      url = url.slice(0, -'/status'.length);
    }
    this.baseUrl = url;
    this.callback = callback;
    this.onIdle = onIdle;
    this.onError = onError;
    this.intervalMs = intervalMs;
  }

  isRunning(): boolean {
    return this.running;
  }

  lastErrorMessage(): string {
    return this.lastError;
  }

  start(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.lastSessionId = '';
    this.lastPhase = '';
    this.lastDetail = '';
    this.lastEventAt = 0;
    this.poll();
  }

  stop(): void {
    this.running = false;
    if (this.timerId !== -1) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
  }

  private scheduleNext(): void {
    if (!this.running) {
      return;
    }
    this.timerId = setTimeout(() => {
      this.poll();
    }, this.intervalMs);
  }

  private poll(): void {
    if (!this.running) {
      return;
    }
    this.fetchOnce().then((result: PollResult) => {
      if (result === PollResult.ERROR || result === PollResult.IDLE) {
        this.onError(this.lastError);
      }
      this.scheduleNext();
    });
  }

  private async fetchOnce(): Promise<PollResult> {
    if (this.inFlight) {
      return PollResult.SAME;
    }
    this.inFlight = true;
    const req = http.createHttp();
    try {
      const resp = await req.request(`${this.baseUrl}/status`, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 3000,
        readTimeout: 3000,
        usingCache: false,
        usingProtocol: http.HttpProtocol.HTTP1_1,
      });
      if (resp.responseCode !== 200) {
        this.lastError = `电脑返回 HTTP ${resp.responseCode}`;
        return PollResult.ERROR;
      }
      const raw = JSON.parse(resp.result as string) as Record<string, Object>;
      if (raw['phase'] === 'idle') {
        if (this.lastSessionId !== '') {
          this.lastSessionId = '';
          this.onIdle();
        }
        this.lastError = '电脑上还没有任何 WorkBuddy 会话';
        return PollResult.IDLE;
      }
      const state = parseTaskState(raw);
      if (state === null) {
        this.lastError = '状态数据格式不正确';
        return PollResult.ERROR;
      }
      this.lastError = '';
      // 只在内容真正变化时回调，避免频繁刷新实况窗
      const changed = state.sessionId !== this.lastSessionId
        || state.phase !== this.lastPhase
        || state.detail !== this.lastDetail
        || state.lastEventAt !== this.lastEventAt;
      if (changed) {
        this.lastSessionId = state.sessionId;
        this.lastPhase = state.phase;
        this.lastDetail = state.detail;
        this.lastEventAt = state.lastEventAt;
        this.callback(state);
        return PollResult.CHANGED;
      }
      return PollResult.SAME;
    } catch (err) {
      const e = err as BusinessError;
      this.lastError = '连不上状态服务，请检查地址是否正确、电脑上的 agent 是否在运行';
      hilog.warn(DOMAIN, TAG, 'fetch failed: %{public}d %{public}s', e.code, e.message);
      return PollResult.ERROR;
    } finally {
      this.inFlight = false;
      req.destroy();
    }
  }
}
