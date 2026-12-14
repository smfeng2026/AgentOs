// 语音播报：系统 TTS，按句排队，支持随时打断。
import { textToSpeech } from '@kit.CoreSpeechKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'GemmaLens';

export class SpeechService {
  private engine: textToSpeech.TextToSpeechEngine | undefined = undefined;
  private queue: string[] = [];
  private speaking: boolean = false;
  private currentId: string = '';
  private seq: number = 0;
  private muted: boolean = false;
  private onIdle: (() => void) | undefined = undefined;

  setOnIdle(cb: (() => void) | undefined): void {
    this.onIdle = cb;
  }

  setMuted(muted: boolean): void {
    this.muted = muted;
    if (muted) {
      this.stop();
    }
  }

  isSpeaking(): boolean {
    return this.speaking;
  }

  // 返回 false 表示设备没有可用的 TTS 引擎，界面照常显示文字。
  async init(): Promise<boolean> {
    if (this.engine !== undefined) {
      return true;
    }
    try {
      const params: textToSpeech.CreateEngineParams = {
        language: 'zh-CN',
        person: 0,
        online: 1
      };
      const engine = await textToSpeech.createEngine(params);
      const listener: textToSpeech.SpeakListener = {
        onStart: (requestId: string, response: textToSpeech.StartResponse): void => {
        },
        onComplete: (requestId: string, response: textToSpeech.CompleteResponse): void => {
          this.handleDone(requestId);
        },
        onStop: (requestId: string, response: textToSpeech.StopResponse): void => {
          this.handleDone(requestId);
        },
        onError: (requestId: string, errorCode: number, errorMessage: string): void => {
          hilog.warn(DOMAIN, TAG, 'tts error %{public}d %{public}s', errorCode, errorMessage);
          this.handleDone(requestId);
        }
      };
      engine.setListener(listener);
      this.engine = engine;
      return true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'tts unavailable: %{public}s', JSON.stringify(e));
      return false;
    }
  }

  speak(text: string): void {
    const t = text.trim();
    if (t.length === 0 || this.muted || this.engine === undefined) {
      return;
    }
    this.queue.push(t);
    if (!this.speaking) {
      this.speakNext();
    }
  }

  stop(): void {
    this.queue = [];
    const engine = this.engine;
    if (engine !== undefined && this.speaking) {
      try {
        engine.stop();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'tts stop failed');
      }
    }
    this.speaking = false;
    this.currentId = '';
  }

  release(): void {
    this.stop();
    const engine = this.engine;
    this.engine = undefined;
    if (engine !== undefined) {
      try {
        engine.shutdown();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'tts shutdown failed');
      }
    }
  }

  private speakNext(): void {
    const engine = this.engine;
    if (engine === undefined || this.queue.length === 0) {
      this.speaking = false;
      return;
    }
    const text = this.queue.shift() as string;
    this.seq++;
    this.currentId = `gemma-${this.seq}`;
    this.speaking = true;
    const params: textToSpeech.SpeakParams = {
      requestId: this.currentId,
      extraParams: { speed: 1.0, volume: 1.0, pitch: 1.0 }
    };
    try {
      engine.speak(text, params);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'tts speak failed');
      this.speaking = false;
    }
  }

  private handleDone(requestId: string): void {
    if (requestId !== this.currentId) {
      return; // 旧请求的回调
    }
    this.currentId = '';
    if (this.queue.length > 0) {
      this.speakNext();
      return;
    }
    this.speaking = false;
    if (this.onIdle !== undefined) {
      this.onIdle();
    }
  }
}
