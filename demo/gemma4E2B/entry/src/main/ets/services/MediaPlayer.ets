// 音视频回放：AVPlayer 播放沙箱里的文件；surfaceId 为空时只播声音。
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'GemmaLens';

export class MediaPlayer {
  private player: media.AVPlayer | undefined = undefined;
  private file: fs.File | undefined = undefined;
  private loop: boolean = false;
  private prepared: boolean = false;
  private readyResolve: (() => void) | undefined = undefined;
  private ready: Promise<void> = Promise.resolve();
  private pendingSurfaceId: string = '';
  private loadedPath: string = '';

  onPlayingChange: ((playing: boolean) => void) | undefined = undefined;
  onTime: ((ms: number) => void) | undefined = undefined;
  onDuration: ((ms: number) => void) | undefined = undefined;

  setLoop(loop: boolean): void {
    this.loop = loop;
  }

  isPrepared(): boolean {
    return this.prepared && this.player !== undefined;
  }

  getLoadedPath(): string {
    return this.loadedPath;
  }

  private markReady(): void {
    if (this.readyResolve !== undefined) {
      this.readyResolve();
      this.readyResolve = undefined;
    }
  }

  async load(path: string, surfaceId: string): Promise<void> {
    await this.release();
    this.prepared = false;
    this.pendingSurfaceId = surfaceId;
    this.loadedPath = path;
    this.ready = new Promise<void>((resolve: () => void) => {
      this.readyResolve = resolve;
    });

    const stat = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const player = await media.createAVPlayer();
    this.file = file;
    this.player = player;

    player.on('stateChange', (state: media.AVPlayerState, reason: media.StateChangeReason): void => {
      // fdSrc 设置后状态是异步变为 initialized 的，必须等到 initialized 再 prepare，
      // 否则同步紧跟 prepare 会因状态仍是 idle 而失败，播放器卡在 initialized 无法播放。
      if (state === 'initialized') {
        // surfaceId 只能在 initialized 状态设置（视频渲染窗口），音频为空则跳过
        if (this.pendingSurfaceId.length > 0) {
          player.surfaceId = this.pendingSurfaceId;
        }
        player.prepare().catch((e: Error) => {
          hilog.warn(DOMAIN, TAG, 'prepare failed: %{public}s', e.message);
          this.markReady();
        });
      } else if (state === 'prepared') {
        // 默认 VIDEO_SCALE_TYPE_FIT 会拉伸变形；SCALED_ASPECT 按比例缩放、短边居中（黑边），不改原视频比例
        if (this.pendingSurfaceId.length > 0) {
          player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
        }
        this.prepared = true;
        this.markReady();
      }
      this.handleState(state);
    });
    player.on('timeUpdate', (time: number): void => {
      if (this.onTime !== undefined) {
        this.onTime(time);
      }
    });
    player.on('durationUpdate', (duration: number): void => {
      if (this.onDuration !== undefined) {
        this.onDuration(duration);
      }
    });
    player.on('error', (err: BusinessError): void => {
      hilog.error(DOMAIN, TAG, 'player error %{public}d %{public}s', err.code, err.message);
      this.markReady();
    });

    const src: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: stat.size };
    player.fdSrc = src;

    // 等到 prepared（或出错/超时）再继续，避免阻塞调用方
    const timeout = new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, 10000);
    });
    await Promise.race([this.ready, timeout]);
  }

  async play(): Promise<void> {
    const player = this.player;
    if (player === undefined) {
      return;
    }
    // 可能用户在 prepared 之前就点了播放，先等就绪
    const timeout = new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, 10000);
    });
    await Promise.race([this.ready, timeout]);
    const state = player.state;
    if (state !== 'prepared' && state !== 'paused' && state !== 'completed') {
      hilog.warn(DOMAIN, TAG, 'play skipped: state=%{public}s', state);
      return;
    }
    try {
      await player.play();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'play failed: %{public}s', (e as Error).message);
    }
  }

  async pause(): Promise<void> {
    const player = this.player;
    if (player === undefined || player.state !== 'playing') {
      return;
    }
    try {
      await player.pause();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'pause failed: %{public}s', (e as Error).message);
    }
  }

  async release(): Promise<void> {
    this.prepared = false;
    this.loadedPath = '';
    this.markReady();
    this.ready = Promise.resolve();
    const player = this.player;
    const file = this.file;
    this.player = undefined;
    this.file = undefined;

    if (player !== undefined) {
      try {
        player.off('stateChange');
        player.off('timeUpdate');
        player.off('durationUpdate');
        player.off('error');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'player off failed');
      }
      try {
        await player.stop();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'player stop failed');
      }
      try {
        await player.release();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'player release failed');
      }
    }
    if (file !== undefined) {
      try {
        fs.closeSync(file);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'file close failed');
      }
    }
  }

  private handleState(state: media.AVPlayerState): void {
    const player = this.player;
    if (player === undefined) {
      return;
    }
    if (state === 'playing') {
      if (this.onPlayingChange !== undefined) {
        this.onPlayingChange(true);
      }
    } else if (state === 'paused' || state === 'stopped' || state === 'completed') {
      if (this.onPlayingChange !== undefined) {
        this.onPlayingChange(false);
      }
      if (state === 'completed' && this.loop) {
        player.seek(0);
        player.play();
      }
    }
  }
}
