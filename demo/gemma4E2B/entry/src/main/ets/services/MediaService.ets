// 媒体输入：系统选择器、拍照、视频抽帧。
import { common } from '@kit.AbilityKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { ModelFiles } from '../model/ModelFiles';
import { VideoFrame } from '../model/ChatModels';
import { normalizeImage, packJpeg } from './ImageUtil';

const IMAGE_MAX_SIDE: number = 1536;
const FRAME_MAX_SIDE: number = 448; // 约 70 个视觉 token 一帧

export class VideoInfo {
  durationMs: number = 0;
  width: number = 0;
  height: number = 0;
  hasAudio: boolean = false;
}

export class PickedAudio {
  path: string = '';
  name: string = '';

  constructor(path: string, name: string) {
    this.path = path;
    this.name = name;
  }
}

export class MediaService {
  // 系统相机拍照，返回归一后的 JPEG 路径；用户取消返回空串。
  static async takePhoto(context: common.Context): Promise<string> {
    const profile = new cameraPicker.PickerProfile();
    profile.cameraPosition = camera.CameraPosition.CAMERA_POSITION_BACK;
    const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile);
    if (result.resultUri.length === 0) {
      return '';
    }
    const copied = MediaService.copyUri(context, result.resultUri, 'photo', 'jpg');
    const dest = ModelFiles.newMediaPath(context, 'image', 'jpg');
    return await normalizeImage(copied, dest, IMAGE_MAX_SIDE);
  }

  static async pickImage(context: common.Context): Promise<string> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = 1;
    const viewPicker = new photoAccessHelper.PhotoViewPicker();
    const result = await viewPicker.select(options);
    if (result.photoUris.length === 0) {
      return '';
    }
    const copied = MediaService.copyUri(context, result.photoUris[0], 'photo', 'jpg');
    const dest = ModelFiles.newMediaPath(context, 'image', 'jpg');
    return await normalizeImage(copied, dest, IMAGE_MAX_SIDE);
  }

  static async pickVideo(context: common.Context): Promise<string> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE;
    options.maxSelectNumber = 1;
    const viewPicker = new photoAccessHelper.PhotoViewPicker();
    const result = await viewPicker.select(options);
    if (result.photoUris.length === 0) {
      return '';
    }
    return MediaService.copyUri(context, result.photoUris[0], 'video', 'mp4');
  }

  // 音频文件走文档选择器；libmtmd 端的 miniaudio 能解码 wav / mp3 / flac。
  static async pickAudio(context: common.Context): Promise<PickedAudio> {
    const options = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['.wav', '.mp3', '.flac'];
    const documentPicker = new picker.DocumentViewPicker(context);
    const uris = await documentPicker.select(options);
    if (uris.length === 0) {
      return new PickedAudio('', '');
    }
    const name = new fileUri.FileUri(uris[0]).name;
    const dot = name.lastIndexOf('.');
    const ext = dot >= 0 ? name.substring(dot + 1).toLowerCase() : 'wav';
    const path = MediaService.copyUri(context, uris[0], 'audio', ext);
    return new PickedAudio(path, name);
  }

  static async videoInfo(path: string): Promise<VideoInfo> {
    const info = new VideoInfo();
    const stat = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const extractor = await media.createAVMetadataExtractor();
    try {
      const src: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: stat.size };
      extractor.fdSrc = src;
      const metadata = await extractor.fetchMetadata();
      info.durationMs = Number(metadata.duration ?? '0');
      info.width = Number(metadata.videoWidth ?? '0');
      info.height = Number(metadata.videoHeight ?? '0');
      info.hasAudio = metadata.hasAudio === 'yes';
    } finally {
      await extractor.release();
      fs.closeSync(file);
    }
    return info;
  }

  // 在整段视频上均匀取 count 帧，首尾各留 1% 避免取到黑帧。
  static async extractFrames(context: common.Context, path: string, info: VideoInfo,
    count: number): Promise<VideoFrame[]> {
    const frames: VideoFrame[] = [];
    if (info.durationMs <= 0 || info.width <= 0 || info.height <= 0 || count <= 0) {
      return frames;
    }
    const stat = fs.statSync(path);
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const generator = await media.createAVImageGenerator();
    try {
      const src: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: stat.size };
      generator.fdSrc = src;

      const scale = Math.min(1, FRAME_MAX_SIDE / Math.max(info.width, info.height));
      const params: media.PixelMapParams = {
        width: Math.max(16, Math.round(info.width * scale)),
        height: Math.max(16, Math.round(info.height * scale))
      };

      for (let i = 0; i < count; i++) {
        const ratio = count === 1 ? 0.5 : i / (count - 1);
        const t = info.durationMs * (0.01 + 0.98 * ratio);
        const pixelMap = await generator.fetchFrameByTime(Math.round(t * 1000),
          media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, params);
        const frame = new VideoFrame();
        frame.path = ModelFiles.newMediaPath(context, 'frame', 'jpg');
        frame.timestampMs = Math.round(t);
        try {
          await packJpeg(pixelMap, frame.path, 80);
          frames.push(frame);
        } finally {
          await pixelMap.release();
        }
      }
    } finally {
      await generator.release();
      fs.closeSync(file);
    }
    return frames;
  }

  private static copyUri(context: common.Context, uri: string, prefix: string, ext: string): string {
    const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const dest = ModelFiles.newMediaPath(context, prefix, ext);
      fs.copyFileSync(src.fd, dest);
      return dest;
    } finally {
      fs.closeSync(src);
    }
  }
}
