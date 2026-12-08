// 首次运行把 rawfile 中的 MNN 权重复制到应用沙箱（MNN 需要真实文件路径）
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

const MODEL_FILES: string[] = ['llm.mnn', 'llm.mnn.weight', 'tokenizer.mtok', 'llm_config.json', 'config.json'];
const CHUNK = 8 * 1024 * 1024;
// v2: 修复 readSync offset 语义（相对文件指针）导致的权重损坏；版本号变化强制重拷
// v3: 替换为 MNN-Pocket-0.3B INT4（~175MB），旧 Qwen3-0.6B INT8 沙箱文件必须失效
// v4: 替换为 v5-a3 QAT 蒸馏权重 + 同步训练版 prompt/证据-action 修复层，强制重拷
const COPY_VERSION = '4';

export function modelDir(ctx: common.Context): string {
  return ctx.filesDir + '/model';
}

async function copyOne(ctx: common.Context, name: string, onProgress: (done: number, total: number) => void): Promise<void> {
  const raw = await ctx.resourceManager.getRawFd('model/' + name);
  const dest = modelDir(ctx) + '/' + name;
  const file = fs.openSync(dest, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  const buf = new ArrayBuffer(CHUNK);
  let pos = 0;
  try {
    // 先把文件指针定位到 rawfile 在 HAP 中的起始偏移，之后顺序读取（offset 是相对指针的增量，不能累加绝对偏移）
    fs.lseek(raw.fd, raw.offset, fs.WhenceType.SEEK_SET);
    while (pos < raw.length) {
      const want = Math.min(CHUNK, raw.length - pos);
      const n = fs.readSync(raw.fd, buf, { length: want });
      if (n <= 0) {
        break;
      }
      fs.writeSync(file.fd, buf, { length: n });
      pos += n;
      onProgress(pos, raw.length);
    }
    if (pos !== raw.length) {
      throw new Error(`复制不完整: ${name} ${pos}/${raw.length}`);
    }
  } finally {
    fs.closeSync(file);
    await ctx.resourceManager.closeRawFd('model/' + name);
  }
}

// 已存在且大小一致且版本标记匹配则跳过；否则重拷
export async function ensureModel(ctx: common.Context, onProgress: (done: number, total: number) => void): Promise<void> {
  const dir = modelDir(ctx);
  if (!fs.accessSync(dir)) {
    fs.mkdirSync(dir);
  }
  const marker = dir + '/.copy_version';
  const versionOk = fs.accessSync(marker) && fs.readTextSync(marker) === COPY_VERSION;
  let totalAll = 0;
  const sizes: number[] = [];
  for (const name of MODEL_FILES) {
    const raw = await ctx.resourceManager.getRawFd('model/' + name);
    sizes.push(raw.length);
    totalAll += raw.length;
    await ctx.resourceManager.closeRawFd('model/' + name);
  }
  let doneBase = 0;
  for (let i = 0; i < MODEL_FILES.length; i++) {
    const name = MODEL_FILES[i];
    const dest = dir + '/' + name;
    if (versionOk && fs.accessSync(dest) && fs.statSync(dest).size === sizes[i]) {
      doneBase += sizes[i];
      onProgress(doneBase, totalAll);
      continue;
    }
    const base = doneBase;
    await copyOne(ctx, name, (done: number, _total: number): void => {
      onProgress(base + done, totalAll);
    });
    doneBase += sizes[i];
  }
  const mf = fs.openSync(marker, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
  const mbuf = new ArrayBuffer(COPY_VERSION.length);
  const mview = new Uint8Array(mbuf);
  for (let i = 0; i < COPY_VERSION.length; i++) {
    mview[i] = COPY_VERSION.charCodeAt(i);
  }
  fs.writeSync(mf.fd, mbuf, { length: COPY_VERSION.length });
  fs.closeSync(mf);
}