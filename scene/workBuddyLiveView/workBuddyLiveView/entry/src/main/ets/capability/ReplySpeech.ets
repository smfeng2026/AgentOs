import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { speechRecognizer } from '@kit.CoreSpeechKit';

/** 本机普通话转写。只把转写文本交还给草稿编辑器。 */
export class ReplySpeech {
  private id: string = '';
  private engine?: speechRecognizer.SpeechRecognitionEngine;
  private capturer?: audio.AudioCapturer;
  private latest: string = '';
  private finishing: boolean = false;
  private timer: number = -1;
  private cleanup: Promise<void> = Promise.resolve();

  private readonly report: (text: string, done: boolean, error: string) => void;

  constructor(report: (text: string, done: boolean, error: string) => void) {
    this.report = report;
  }

  async start(context: common.UIAbilityContext): Promise<void> {
    if (this.id) return;
    const id = 'wb-' + Date.now();
    this.id = id;
    this.latest = '';
    this.finishing = false;
    try {
      await this.cleanup;
      if (this.id !== id) return;
      const permissions = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context,
        ['ohos.permission.MICROPHONE']);
      if (this.id !== id) return;
      if (permissions.authResults[0] !== 0) {
        this.complete('请允许麦克风权限，或使用键盘输入');
        return;
      }
      const engine = await speechRecognizer.createEngine({ language: 'zh-CN', online: 1 });
      if (this.id !== id) {
        engine.shutdown();
        return;
      }
      this.engine = engine;
      engine.setListener({
        onStart: (sessionId: string, _: string) => { if (sessionId === this.id) this.capture(sessionId, engine); },
        onEvent: (_id: string, _code: number, _message: string) => {},
        onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult) => {
          if (sessionId === this.id) {
            this.latest = result.result;
            this.report(this.latest, false, '');
          }
        },
        onComplete: (sessionId: string, _: string) => { if (sessionId === this.id) this.complete(''); },
        onError: (sessionId: string, _code: number, _message: string) => {
          if (sessionId === this.id) this.complete('语音识别失败，可重试或使用键盘');
        }
      });
      engine.startListening({
        sessionId: id,
        audioInfo: { audioType: 'pcm', sampleRate: 16000, soundChannel: 1, sampleBit: 16 }
      });
    } catch (_) {
      if (this.id === id) this.complete('语音服务不可用，可使用键盘输入');
    }
  }

  private async capture(id: string, engine: speechRecognizer.SpeechRecognitionEngine): Promise<void> {
    try {
      if (this.finishing) return;
      const capturer = await audio.createAudioCapturer({
        streamInfo: {
          samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
          channels: audio.AudioChannel.CHANNEL_1,
          sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
        },
        capturerInfo: { source: audio.SourceType.SOURCE_TYPE_MIC, capturerFlags: 0 }
      });
      if (id !== this.id || this.finishing) {
        await capturer.release();
        return;
      }
      this.capturer = capturer;
      const frame = new Uint8Array(640);
      let filled = 0;
      capturer.on('readData', (buffer: ArrayBuffer) => {
        if (this.id !== id || this.finishing) return;
        const bytes = new Uint8Array(buffer);
        try {
          for (let offset = 0; offset < bytes.length;) {
            const count = Math.min(frame.length - filled, bytes.length - offset);
            frame.set(bytes.subarray(offset, offset + count), filled);
            filled += count;
            offset += count;
            if (filled === frame.length) {
              engine.writeAudio(id, frame);
              filled = 0;
            }
          }
        } catch (_) {
          if (this.id === id) this.complete('语音读取失败，请重试');
        }
      });
      await capturer.start();
    } catch (_) {
      if (this.id === id && !this.finishing) this.complete('无法打开麦克风，请检查权限');
    }
  }

  finish(): void {
    if (!this.id || this.finishing) return;
    const engine = this.engine;
    if (!engine || !this.capturer) {
      this.complete('语音还未开始，请再试一次');
      return;
    }
    this.finishing = true;
    const id = this.id;
    try {
      this.timer = setTimeout(() => { if (this.id === id) this.complete(''); }, 4000);
      engine.finish(id);
    } catch (_) {
      this.complete('语音识别未完成，请重试');
    }
  }

  cancel(): void {
    if (!this.id) return;
    this.release();
  }

  private complete(error: string): void {
    const text = this.latest.trim();
    this.release();
    this.report(text, true, error || (text ? '' : '没有识别到语音，请重试'));
  }

  private release(): void {
    this.id = '';
    clearTimeout(this.timer);
    const capturer = this.capturer;
    const engine = this.engine;
    this.capturer = undefined;
    this.engine = undefined;
    this.cleanup = this.cleanup.then(async () => {
      if (capturer) {
        try { capturer.off('readData'); } catch (_) {}
        try { await capturer.stop(); } catch (_) {}
        try { await capturer.release(); } catch (_) {}
      }
      try { engine?.shutdown(); } catch (_) {}
    });
  }
}
