// 图片工具：PixelMap 存 JPEG；把任意图片归一成模型能读的 JPEG。
import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';

export async function packJpeg(pixelMap: image.PixelMap, destPath: string, quality: number): Promise<void> {
  const packer = image.createImagePacker();
  try {
    const option: image.PackingOption = { format: 'image/jpeg', quality: quality };
    const data = await packer.packToData(pixelMap, option);
    const file = fs.openSync(destPath, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    try {
      fs.writeSync(file.fd, data);
    } finally {
      fs.closeSync(file);
    }
  } finally {
    packer.release();
  }
}

function orientationDegrees(orientation: string): number {
  switch (orientation) {
    case 'Right-top':
      return 90;
    case 'Bottom-right':
      return 180;
    case 'Left-bottom':
      return 270;
    default:
      return 0;
  }
}

// 读入任意格式图片，按 EXIF 方向摆正，长边不超过 maxSide，存成 JPEG。
// stb_image 只认 jpg/png/bmp/gif 等，HEIC 这类格式必须先转。
export async function normalizeImage(srcPath: string, destPath: string, maxSide: number): Promise<string> {
  const source = image.createImageSource(srcPath);
  try {
    const info = await source.getImageInfo();
    const w = info.size.width;
    const h = info.size.height;
    if (w <= 0 || h <= 0) {
      throw new Error('图片尺寸无效');
    }
    const scale = Math.min(1, maxSide / Math.max(w, h));
    const size: image.Size = {
      width: Math.max(1, Math.round(w * scale)),
      height: Math.max(1, Math.round(h * scale))
    };
    const options: image.DecodingOptions = { editable: true, desiredSize: size };
    const pixelMap = await source.createPixelMap(options);
    try {
      let degrees = 0;
      try {
        degrees = orientationDegrees(await source.getImageProperty(image.PropertyKey.ORIENTATION));
      } catch (e) {
        degrees = 0;
      }
      if (degrees !== 0) {
        await pixelMap.rotate(degrees);
      }
      await packJpeg(pixelMap, destPath, 88);
    } finally {
      await pixelMap.release();
    }
    return destPath;
  } finally {
    await source.release();
  }
}
