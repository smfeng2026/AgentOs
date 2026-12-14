// 麦克风录音：16 kHz 单声道 PCM，写成 WAV；带简单的能量 VAD。
import { audio } from '@kit.AudioKit';
import { fileIo as fs, WriteOptions } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'GemmaLens';

const SAMPLE_RATE: number = 16000;
const SPEECH_THRESHOLD: number = 0.015; // 约 -36 dBFS
const SILENCE_LIMIT_MS: number = 900;   // 说完后静音多久自动结束
const MIN_SPEECH_MS: number = 350;      // 至少说了这么久才启用自动结束
const MAX_DURATION_MS: number = 30000;

export interface RecorderCallbacks {
  onLevel: (level: number) => void;
  onSilence: () => void;
}

export class AudioRecorder {
  private capturer: audio.AudioCapturer | undefined = undefined;
  private file: fs.File | undefined = undefined;
  private callbacks: RecorderCallbacks | undefined = undefined;
  private dataBytes: number = 0;
  private elapsedMs: number = 0;
  private speechMs: number = 0;
  private silenceMs: number = 0;
  private silenceFired: boolean = false;

  durationMs(): number {
    return this.elapsedMs;
  }

  async start(path: string, callbacks: RecorderCallbacks): Promise<void> {
    await this.stop();

    const streamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const capturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_MIC,
      capturerFlags: 0
    };
    const options: audio.AudioCapturerOptions = {
      streamInfo: streamInfo,
      capturerInfo: capturerInfo
    };

    const capturer = await audio.createAudioCapturer(options);
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    fs.writeSync(file.fd, AudioRecorder.wavHeader(0));

    this.capturer = capturer;
    this.file = file;
    this.callbacks = callbacks;
    this.dataBytes = 0;
    this.elapsedMs = 0;
    this.speechMs = 0;
    this.silenceMs = 0;
    this.silenceFired = false;

    capturer.on('readData', (buffer: ArrayBuffer): void => {
      this.onData(buffer);
    });
    await capturer.start();
  }

  async stop(): Promise<void> {
    const capturer = this.capturer;
    const file = this.file;
    this.capturer = undefined;
    this.file = undefined;
    this.callbacks = undefined;

    if (capturer !== undefined) {
      try {
        capturer.off('readData');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'off readData failed');
      }
      try {
        await capturer.stop();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'capturer stop failed');
      }
      try {
        await capturer.release();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'capturer release failed');
      }
    }
    if (file !== undefined) {
      try {
        if (this.dataBytes > 0) {
          const atStart: WriteOptions = { offset: 0 };
          fs.writeSync(file.fd, AudioRecorder.wavHeader(this.dataBytes), atStart);
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'wav header write failed');
      }
      fs.closeSync(file);
    }
  }

  private onData(buffer: ArrayBuffer): void {
    const file = this.file;
    const callbacks = this.callbacks;
    if (file === undefined || callbacks === undefined) {
      return;
    }
    try {
      fs.writeSync(file.fd, buffer);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'audio write failed');
      return;
    }
    this.dataBytes += buffer.byteLength;

    const samples = new Int16Array(buffer);
    let sum = 0;
    for (let i = 0; i < samples.length; i++) {
      const v = samples[i];
      sum += v * v;
    }
    const rms = samples.length > 0 ? Math.sqrt(sum / samples.length) / 32768 : 0;
    const frameMs = samples.length * 1000 / SAMPLE_RATE;
    this.elapsedMs += frameMs;

    callbacks.onLevel(Math.min(1, rms * 6));

    if (rms > SPEECH_THRESHOLD) {
      this.speechMs += frameMs;
      this.silenceMs = 0;
    } else if (this.speechMs >= MIN_SPEECH_MS) {
      this.silenceMs += frameMs;
    }

    const done = this.silenceMs >= SILENCE_LIMIT_MS || this.elapsedMs >= MAX_DURATION_MS;
    if (done && !this.silenceFired) {
      this.silenceFired = true;
      callbacks.onSilence();
    }
  }

  // 44 字节 PCM WAV 头
  private static wavHeader(dataBytes: number): ArrayBuffer {
    const buf = new ArrayBuffer(44);
    const view = new DataView(buf);
    const channels = 1;
    const bitsPerSample = 16;
    const byteRate = SAMPLE_RATE * channels * bitsPerSample / 8;

    AudioRecorder.ascii(view, 0, 'RIFF');
    view.setUint32(4, 36 + dataBytes, true);
    AudioRecorder.ascii(view, 8, 'WAVE');
    AudioRecorder.ascii(view, 12, 'fmt ');
    view.setUint32(16, 16, true);
    view.setUint16(20, 1, true);
    view.setUint16(22, channels, true);
    view.setUint32(24, SAMPLE_RATE, true);
    view.setUint32(28, byteRate, true);
    view.setUint16(32, channels * bitsPerSample / 8, true);
    view.setUint16(34, bitsPerSample, true);
    AudioRecorder.ascii(view, 36, 'data');
    view.setUint32(40, dataBytes, true);
    return buf;
  }

  private static ascii(view: DataView, offset: number, text: string): void {
    for (let i = 0; i < text.length; i++) {
      view.setUint8(offset + i, text.charCodeAt(i));
    }
  }
}
