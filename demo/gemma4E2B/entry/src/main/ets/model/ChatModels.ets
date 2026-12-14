// 界面用到的数据模型。
export enum Mode {
  LIVE = 0,
  TEXT = 1,
  AUDIO = 2,
  IMAGE = 3,
  VIDEO = 4
}

export enum Phase {
  LOADING = 0,
  READY = 1,
  LISTENING = 2,
  THINKING = 3,
  SPEAKING = 4,
  ERROR = 5
}

export class ChatMessage {
  id: number = 0;
  role: string = 'user';
  text: string = '';
  thinking: string = '';
  tag: string = '';
  mediaPath: string = '';
  stats: string = '';
  failed: boolean = false;

  constructor(id: number, role: string, text: string, tag: string) {
    this.id = id;
    this.role = role;
    this.text = text;
    this.tag = tag;
  }
}

export class VideoFrame {
  path: string = '';
  timestampMs: number = 0;
}

export function modeLabel(mode: Mode): string {
  switch (mode) {
    case Mode.LIVE:
      return '实时';
    case Mode.TEXT:
      return '文本';
    case Mode.AUDIO:
      return '音频';
    case Mode.IMAGE:
      return '图片';
    case Mode.VIDEO:
      return '视频';
    default:
      return '';
  }
}

export function formatDuration(ms: number): string {
  const total = Math.max(0, Math.round(ms / 1000));
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

export function formatBytes(bytes: number): string {
  if (bytes >= 1073741824) {
    return `${(bytes / 1073741824).toFixed(2)} GB`;
  }
  if (bytes >= 1048576) {
    return `${(bytes / 1048576).toFixed(0)} MB`;
  }
  return `${bytes} B`;
}
