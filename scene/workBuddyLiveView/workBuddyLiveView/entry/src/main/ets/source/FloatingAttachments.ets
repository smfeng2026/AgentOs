import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { camera, cameraPicker } from '@kit.CameraKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';

const MAX_DOCUMENT_BYTES = 2 * 1024 * 1024;

export interface EvidenceDocument {
  name: string;
  base64: string;
}

export async function pickEvidenceDocument(context: common.UIAbilityContext): Promise<EvidenceDocument | undefined> {
  const options = new picker.DocumentSelectOptions();
  options.maxSelectNumber = 1;
  const selection = await new picker.DocumentViewPicker(context).select(options);
  const uri = selection[0];
  if (!uri) return undefined;
  const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const size = (await fileIo.stat(file.fd)).size;
    if (size > MAX_DOCUMENT_BYTES) throw new Error('单个文件不能超过 2 MiB');
    if (size <= 0) throw new Error('无法添加空文件');
    const buffer = new ArrayBuffer(64 * 1024);
    const contents = new Uint8Array(size);
    for (let start = 0; start < size;) {
      const count = await fileIo.read(file.fd, buffer, { length: Math.min(buffer.byteLength, size - start) });
      if (count <= 0) throw new Error('文件读取不完整，请重新选择');
      contents.set(new Uint8Array(buffer, 0, count), start);
      start += count;
    }
    const name = file.name.replace(/[\x00-\x1F\x7F/\\]/g, '_').trim() || '附件';
    return { name: name.slice(0, 48), base64: new util.Base64Helper().encodeToStringSync(contents) };
  } finally {
    await fileIo.close(file).catch(() => {});
  }
}

export async function pickEvidencePhoto(): Promise<image.PixelMap | undefined> {
  const options = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
  options.maxSelectNumber = 1;
  const result = await new photoAccessHelper.PhotoViewPicker().select(options);
  const uri = result.photoUris[0];
  return uri ? await readPhoto(uri) : undefined;
}

export async function takeEvidencePhoto(context: common.UIAbilityContext): Promise<image.PixelMap | undefined> {
  const path = context.cacheDir + '/wb-floating-photo-' + Date.now() + '.jpg';
  const file = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
  try {
    await fileIo.close(file);
    const photo = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], {
      cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
      saveUri: fileUri.getUriFromPath(path)
    });
    return photo.resultCode === 0 ? await readPhoto(path) : undefined;
  } finally {
    await fileIo.unlink(path).catch(() => {});
  }
}

async function readPhoto(uri: string): Promise<image.PixelMap> {
  const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
  let source: image.ImageSource | undefined;
  try {
    source = image.createImageSource(file.fd);
    return await source.createPixelMap();
  } finally {
    if (source) await source.release().catch(() => {});
    await fileIo.close(file).catch(() => {});
  }
}
