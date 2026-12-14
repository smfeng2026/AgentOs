// 摄像头：XComponent 预览 + 从预览 Surface 抓当前帧存成 JPEG。
import { camera } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { packJpeg } from './ImageUtil';

const DOMAIN: number = 0x0001;
const TAG: string = 'GemmaLens';

export class CameraService {
  private input: camera.CameraInput | undefined = undefined;
  private preview: camera.PreviewOutput | undefined = undefined;
  private session: camera.Session | undefined = undefined;
  private surfaceId: string = '';
  private running: boolean = false;

  isRunning(): boolean {
    return this.running;
  }

  async start(context: common.Context, surfaceId: string): Promise<void> {
    await this.stop();
    hilog.info(DOMAIN, TAG, 'camera start');
    try {
      const manager = camera.getCameraManager(context);
      const devices = manager.getSupportedCameras();
      if (devices.length === 0) {
        throw new Error('没有可用的摄像头');
      }
      let device: camera.CameraDevice | undefined = devices.find(
        (d: camera.CameraDevice) => d.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK);
      if (device === undefined) {
        device = devices[0];
      }
      const capability = manager.getSupportedOutputCapability(device, camera.SceneMode.NORMAL_PHOTO);
      const profile = CameraService.pickProfile(capability.previewProfiles);

      const input = manager.createCameraInput(device);
      await input.open();
      const preview = manager.createPreviewOutput(profile, surfaceId);
      const session: camera.Session = manager.createSession(camera.SceneMode.NORMAL_PHOTO);
      session.beginConfig();
      session.addInput(input);
      session.addOutput(preview);
      await session.commitConfig();
      await session.start();

      this.input = input;
      this.preview = preview;
      this.session = session;
      this.surfaceId = surfaceId;
      this.running = true;
      hilog.info(DOMAIN, TAG, 'camera started');
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'camera start failed: %{public}s', (e as Error).message);
      await this.stop();
      throw new Error(`摄像头启动失败：${(e as Error).message}`);
    }
  }

  async stop(): Promise<void> {
    if (this.running) {
      hilog.info(DOMAIN, TAG, 'camera stopped');
    }
    this.running = false;
    const session = this.session;
    const preview = this.preview;
    const input = this.input;
    this.session = undefined;
    this.preview = undefined;
    this.input = undefined;

    if (session !== undefined) {
      try {
        await session.stop();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'session stop failed');
      }
      try {
        await session.release();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'session release failed');
      }
    }
    if (preview !== undefined) {
      try {
        await preview.release();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'preview release failed');
      }
    }
    if (input !== undefined) {
      try {
        await input.close();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'input release failed');
      }
    }
  }

  // 抓取预览画面当前帧。不打断预览，不需要快门。
  async captureFrame(destPath: string): Promise<string> {
    if (!this.running) {
      throw new Error('摄像头未启动');
    }
    const pixelMap = image.createPixelMapFromSurfaceSync(this.surfaceId);
    try {
      await packJpeg(pixelMap, destPath, 85);
      const info = pixelMap.getImageInfoSync();
      hilog.info(DOMAIN, TAG, 'frame captured %{public}dx%{public}d', info.size.width, info.size.height);
    } finally {
      await pixelMap.release();
    }
    return destPath;
  }

  // 选最接近 1280x720 的预览规格
  private static pickProfile(profiles: camera.Profile[]): camera.Profile {
    const target = 1280 * 720;
    let best = profiles[0];
    let bestScore = Number.MAX_VALUE;
    for (const p of profiles) {
      const score = Math.abs(p.size.width * p.size.height - target);
      if (score < bestScore) {
        bestScore = score;
        best = p;
      }
    }
    return best;
  }
}
