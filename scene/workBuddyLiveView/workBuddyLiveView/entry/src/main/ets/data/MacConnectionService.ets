import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TaskEvent, DecisionResult, parseDecisionResult, parseTaskEvent } from './TaskStateManager';

const DOMAIN = 0x0001;
const TAG = 'WbMacConnection';
/** 接收日志的标记，只看这些日志：hdc shell hilog -T WbMacRx */
const RX_TAG = 'WbMacRx';
/** hilog 单条日志有长度上限，过长的消息分段输出 */
const LOG_CHUNK_CHARS = 3000;
/** 是否把电脑推送的原始内容写入系统日志（含任务标题、命令等摘要）；不需要时改为 false */
const LOG_RAW_MESSAGES = true;
/** 重连间隔：从 1 秒开始逐次翻倍，最长 15 秒 */
const RECONNECT_MIN_MS = 1000;
const RECONNECT_MAX_MS = 15000;

/** 收到 Bridge 推送事件时的回调 */
export type TaskEventHandler = (event: TaskEvent) => void;
/** 连接状态变化时的回调 */
export type ConnectionStateHandler = (connected: boolean, message: string) => void;
/** Bridge 处理完手机发来的决定后的回调 */
export type DecisionResultHandler = (result: DecisionResult) => void;

/** 由用户填写的电脑地址得到 Bridge 的 WebSocket 地址 */
export function webSocketUrl(baseUrl: string, token: string): string {
  let url = baseUrl.trim().replace(/\/+$/, '');
  // 兼容早期版本保存的、带 /status 后缀的地址
  if (url.endsWith('/status')) {
    url = url.substring(0, url.length - '/status'.length);
  }
  const secure = url.startsWith('https://');
  const host = url.replace(/^https?:\/\//, '');
  const target = `${secure ? 'wss' : 'ws'}://${host}/ws`;
  return token.length > 0 ? `${target}?token=${encodeURIComponent(token)}` : target;
}

/** 把电脑推送的原始内容写入系统日志；超过单条上限时分段，保证内容完整 */
function logReceived(prefix: string, text: string): void {
  if (!LOG_RAW_MESSAGES) {
    return;
  }
  const total = Math.max(1, Math.ceil(text.length / LOG_CHUNK_CHARS));
  for (let i = 0; i < total; i++) {
    const part = text.substring(i * LOG_CHUNK_CHARS, (i + 1) * LOG_CHUNK_CHARS);
    const head = total > 1 ? `${prefix}[第 ${i + 1}/${total} 段] ` : `${prefix} `;
    hilog.info(DOMAIN, RX_TAG, '%{public}s%{public}s', head, part);
  }
}

/**
 * 与电脑侧 Bridge 的实时连接。
 *
 * Bridge 在收到任务事件时推送 task.discovered / task.update / task.ended；
 * 连接建立后会先收到一条当前快照。连接断开时自动重连。
 */
export class MacConnectionService {
  private readonly url: string;
  private readonly onEvent: TaskEventHandler;
  private readonly onState: ConnectionStateHandler;
  private onDecisionResult: DecisionResultHandler | undefined = undefined;
  private socket: webSocket.WebSocket | undefined = undefined;
  private running: boolean = false;
  private reconnectTimer: number = -1;
  private reconnectDelay: number = RECONNECT_MIN_MS;

  constructor(baseUrl: string, token: string, onEvent: TaskEventHandler, onState: ConnectionStateHandler) {
    this.url = webSocketUrl(baseUrl, token);
    this.onEvent = onEvent;
    this.onState = onState;
  }

  /** 设置决定处理结果的回调 */
  setDecisionResultHandler(handler: DecisionResultHandler): void {
    this.onDecisionResult = handler;
  }

  /**
   * 把用户在手机上选择的选项发给电脑。
   * @returns 是否已发出；未连接时返回 false
   */
  sendDecision(decisionId: string, option: string): boolean {
    const socket = this.socket;
    if (socket === undefined) {
      hilog.warn(DOMAIN, RX_TAG, '[发送] 未连接电脑，决定没有发出');
      return false;
    }
    const message = JSON.stringify({ type: 'decision.response', decisionId: decisionId, option: option });
    hilog.info(DOMAIN, RX_TAG, '[发送] decision.response id=%{public}s option=%{public}s', decisionId, option);
    socket.send(message, (err: BusinessError) => {
      if (err) {
        hilog.warn(DOMAIN, RX_TAG, '[发送] 失败 %{public}d %{public}s', err.code, err.message);
        this.onDecisionResult?.({ decisionId, ok: false, message: '发送失败，请检查与电脑的连接' });
      }
    });
    return true;
  }

  start(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.reconnectDelay = RECONNECT_MIN_MS;
    this.connect();
  }

  stop(): void {
    this.running = false;
    this.cancelReconnect();
    const socket = this.socket;
    this.socket = undefined;
    if (socket !== undefined) {
      this.closeSocket(socket);
    }
  }

  private connect(): void {
    if (!this.running) {
      return;
    }
    const socket = webSocket.createWebSocket();
    this.socket = socket;
    socket.on('open', (err: BusinessError, value: Object) => {
      if (err || this.socket !== socket) {
        return;
      }
      this.reconnectDelay = RECONNECT_MIN_MS;
      hilog.info(DOMAIN, RX_TAG, '[连接] 已连接 %{public}s', this.url);
      this.onState(true, '已连接');
    });
    socket.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
      if (err || typeof value !== 'string' || this.socket !== socket) {
        return;
      }
      const logged = value.replace(/("billingPrompt"\s*:\s*)"(?:[^"\\]|\\.)*"/, '$1"<摘要输入已省略>"');
      logReceived('[数据]', logged);
      const result = parseDecisionResult(value);
      if (result !== null) {
        hilog.info(DOMAIN, RX_TAG, '[结果] ok=%{public}s %{public}s', String(result.ok), result.message);
        this.onDecisionResult?.(result);
        return;
      }
      const event = parseTaskEvent(value);
      if (event !== null) {
        this.onEvent(event);
      }
    });
    socket.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      hilog.info(DOMAIN, RX_TAG, '[连接] 已断开，代码 %{public}d', value.code);
      this.handleDisconnect(socket, '连接已断开');
    });
    socket.on('error', (err: BusinessError) => {
      hilog.warn(DOMAIN, RX_TAG, '[连接] 出错 %{public}d %{public}s', err.code, err.message);
    });
    socket.connect(this.url, (err: BusinessError, value: boolean) => {
      if (err) {
        hilog.warn(DOMAIN, RX_TAG, '[连接] 连接失败 %{public}d %{public}s', err.code, err.message);
        this.handleDisconnect(socket, '连不上实时通道');
      }
    });
  }

  /** 连接断开：释放当前连接，并在运行中时安排重连 */
  private handleDisconnect(socket: webSocket.WebSocket, message: string): void {
    if (this.socket === socket) {
      this.socket = undefined;
    }
    this.closeSocket(socket);
    if (!this.running) {
      return;
    }
    this.onState(false, message);
    this.cancelReconnect();
    const delay = this.reconnectDelay;
    this.reconnectDelay = Math.min(delay * 2, RECONNECT_MAX_MS);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      this.connect();
    }, delay);
  }

  private cancelReconnect(): void {
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
  }

  private closeSocket(socket: webSocket.WebSocket): void {
    try {
      socket.off('open');
      socket.off('message');
      socket.off('close');
      socket.off('error');
      socket.close();
    } catch (err) {
      // 对端已经断开时关闭会抛错，可以忽略
      hilog.info(DOMAIN, TAG, 'close websocket: %{public}s', (err as BusinessError).message);
    }
  }
}
