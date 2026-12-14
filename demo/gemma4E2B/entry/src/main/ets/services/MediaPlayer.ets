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

  onPlayingChange: ((playing: boolean) => void) | undefined = undefined;
  onTime: ((ms: number) => void) | undefined = undefined;
  onDuration: ((ms: number) => void) | undefined = undefined;

  setLoop(loop: boolean): void {
    this.loop = loop;
  }

  async load(path: string, surfaceId: string): Promise<void> {
    await this.release();
    const stat = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const player = await media.createAVPlayer();
    this.file = file;
    this.player = player;

    player.on('stateChange', (state: media.AVPlayerState, reason: media.StateChangeReason): void => {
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
    });

    const src: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: stat.size };
    player.fdSrc = src;
    if (surfaceId.length > 0) {
      player.surfaceId = surfaceId;
    }
    await player.prepare();
  }

  async play(): Promise<void> {
    const player = this.player;
    if (player === undefined) {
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
