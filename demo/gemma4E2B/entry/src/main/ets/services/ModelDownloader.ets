// 模型下载：流式 HTTP 下载到应用沙箱，支持断点续传和 sha256 校验。
// 权重有 3.4 GB，hdc file send 写不进应用沙箱（shell 用户没有权限），所以由应用自己下载。
import { fileIo as fs, WriteOptions } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { MMPROJ_FILE, MODEL_FILE } from '../model/ModelFiles';

const DOMAIN: number = 0x0001;
const TAG: string = 'GemmaLens';

const GOOGLE_BASES: string[] = [
  'https://www.modelscope.cn/models/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/master',
  'https://hf-mirror.com/google/gemma-4-E2B-it-qat-q4_0-gguf/resolve/main'
];
const GGML_ORG_BASES: string[] = [
  'https://www.modelscope.cn/models/ggml-org/gemma-4-E2B-it-GGUF/resolve/master',
  'https://hf-mirror.com/ggml-org/gemma-4-E2B-it-GGUF/resolve/main'
];

// 手动指定单一来源时（从电脑传输）用它覆盖所有文件
export const MIRROR_BASES: string[] = GOOGLE_BASES;

export class ModelFileSpec {
  name: string = '';
  size: number = 0;
  sha256: string = '';
  bases: string[] = [];

  constructor(name: string, size: number, sha256: string, bases: string[]) {
    this.name = name;
    this.size = size;
    this.sha256 = sha256;
    this.bases = bases;
  }
}

export const MODEL_SPECS: ModelFileSpec[] = [
  new ModelFileSpec(MODEL_FILE, 3349516256,
    'fa401b55b07ee70a54c6dae3903c783a6e65064312529ea57175cb5f8dec6634', GOOGLE_BASES),
  new ModelFileSpec(MMPROJ_FILE, 557368096,
    '042cc2561806cd3b5cb5efb25cab76911e3100c43cc09d854904f921924b1429', GGML_ORG_BASES)
];

export const MODEL_TOTAL_BYTES: number = 3349516256 + 557368096;

export class DownloadStatus {
  stage: string = 'download'; // download | verify
  fileName: string = '';
  received: number = 0;       // 所有文件累计已下载字节
  total: number = 0;          // 所有文件总字节
  speed: number = 0;          // 字节每秒
}

const WATCHDOG_MS: number = 45000;
const RESET: string = 'reset';
const HASH_CHUNK: number = 4 * 1024 * 1024;

function toHex(data: Uint8Array): string {
  let out = '';
  for (let i = 0; i < data.length; i++) {
    const v = data[i];
    out += (v < 16 ? '0' : '') + v.toString(16);
  }
  return out;
}

export class ModelDownloader {
  private cancelled: boolean = false;
  private request: http.HttpRequest | undefined = undefined;

  cancel(): void {
    this.cancelled = true;
    const request = this.request;
    this.request = undefined;
    if (request !== undefined) {
      try {
        request.destroy();
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'destroy failed');
      }
    }
  }

  // bases: 依次尝试的下载地址前缀；全部失败时抛出最后一个错误。
  async download(context: common.Context, bases: string[],
    onStatus: (status: DownloadStatus) => void): Promise<void> {
    this.cancelled = false;
    const status = new DownloadStatus();
    status.total = MODEL_TOTAL_BYTES;

    let doneBytes = 0;
    for (let i = 0; i < MODEL_SPECS.length; i++) {
      const spec = MODEL_SPECS[i];
      status.fileName = spec.name;
      status.received = doneBytes;
      onStatus(status);

      const finalPath = `${context.filesDir}/${spec.name}`;
      const partPath = `${finalPath}.part`;

      if (this.isComplete(finalPath, spec)) {
        status.stage = 'verify';
        onStatus(status);
        if (await this.sha256File(finalPath, status, doneBytes, onStatus) === spec.sha256) {
          doneBytes += spec.size;
          continue;
        }
        fs.unlinkSync(finalPath);
      }

      let lastError = '没有可用的下载地址';
      let ok = false;
      // bases 是调用方指定的统一来源（从电脑传输）；为空时用每个文件自己的镜像列表
      const sources: string[] = bases.length > 0 ? bases : spec.bases;
      for (let b = 0; b < sources.length && !ok && !this.cancelled; b++) {
        try {
          await this.fetch(`${sources[b]}/${spec.name}`, partPath, spec, status, doneBytes, onStatus);
          status.stage = 'verify';
          onStatus(status);
          const digest = await this.sha256File(partPath, status, doneBytes, onStatus);
          if (digest !== spec.sha256) {
            fs.unlinkSync(partPath);
            lastError = 'sha256 不匹配';
            continue;
          }
          if (fs.accessSync(finalPath)) {
            fs.unlinkSync(finalPath);
          }
          fs.renameSync(partPath, finalPath);
          ok = true;
        } catch (e) {
          lastError = (e as Error).message;
          hilog.warn(DOMAIN, TAG, 'download %{public}s failed: %{public}s', spec.name, lastError);
        }
      }
      if (this.cancelled) {
        throw new Error('已取消');
      }
      if (!ok) {
        throw new Error(`${spec.name}：${lastError}`);
      }
      doneBytes += spec.size;
    }

    status.stage = 'done';
    status.received = status.total;
    onStatus(status);
  }

  private isComplete(path: string, spec: ModelFileSpec): boolean {
    return fs.accessSync(path) && fs.statSync(path).size === spec.size;
  }

  // 下载一个文件到 partPath；已有字节会续传。服务端不支持 Range 时从头重下。
  private fetch(url: string, partPath: string, spec: ModelFileSpec, status: DownloadStatus,
    doneBytes: number, onStatus: (status: DownloadStatus) => void): Promise<void> {
    return new Promise<void>((resolve: () => void, reject: (e: Error) => void) => {
      let have = 0;
      if (fs.accessSync(partPath)) {
        have = fs.statSync(partPath).size;
        if (have > spec.size) {
          fs.unlinkSync(partPath);
          have = 0;
        }
      }

      const file = fs.openSync(partPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
      const request = http.createHttp();
      this.request = request;

      let position = have;
      let settled = false;
      let windowBytes = 0;
      let windowStart = Date.now();
      let lastDataAt = Date.now();
      const watchdog = setInterval((): void => {
        if (Date.now() - lastDataAt > WATCHDOG_MS) {
          finish(new Error('网络超时'));
        }
      }, 5000);

      const finish = (err: Error | undefined): void => {
        if (settled) {
          return;
        }
        settled = true;
        clearInterval(watchdog);
        this.request = undefined;
        try {
          request.destroy();
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'destroy failed');
        }
        fs.closeSync(file);
        if (err !== undefined) {
          reject(err);
        } else {
          resolve();
        }
      };

      // 每次响应头都会回调：重定向、错误页、最终响应。头不合法时先不写数据。
      let headersOk = false;
      request.on('headersReceive', (headers: Object) => {
        if (settled) {
          return;
        }
        const map = headers as Record<string, string>;
        const contentRange = map['content-range'] ?? map['Content-Range'] ?? '';
        const lengthText = map['content-length'] ?? map['Content-Length'] ?? '';
        const length = lengthText.length > 0 ? Number(lengthText) : -1;

        if (contentRange.startsWith(`bytes ${have}-`) && (length < 0 || length === spec.size - have)) {
          headersOk = true; // 续传
          return;
        }
        if (have === 0 && contentRange.length === 0 && length === spec.size) {
          headersOk = true; // 从头下载
          return;
        }
        if (have > 0 && contentRange.length === 0 && length === spec.size) {
          // 服务端忽略了 Range，返回的是整个文件：删掉旧分段从头再来
          try {
            fs.unlinkSync(partPath);
          } catch (e) {
            hilog.warn(DOMAIN, TAG, 'unlink failed');
          }
          finish(new Error(RESET));
          return;
        }
        headersOk = false; // 重定向或错误页
      });

      request.on('dataReceive', (data: ArrayBuffer) => {
        lastDataAt = Date.now();
        if (this.cancelled) {
          finish(new Error('已取消'));
          return;
        }
        if (data.byteLength === 0) {
          return;
        }
        if (!headersOk) {
          finish(new Error('服务器返回的内容与预期不符'));
          return;
        }
        try {
          const at: WriteOptions = { offset: position };
          fs.writeSync(file.fd, data, at);
        } catch (e) {
          finish(new Error(`写入失败：${(e as Error).message}`));
          return;
        }
        position += data.byteLength;
        windowBytes += data.byteLength;

        const now = Date.now();
        const span = now - windowStart;
        if (span >= 1000) {
          status.speed = windowBytes * 1000 / span;
          windowBytes = 0;
          windowStart = now;
        }
        status.stage = 'download';
        status.received = doneBytes + position;
        onStatus(status);
      });

      request.on('dataEnd', () => {
        if (position === spec.size) {
          finish(undefined);
        } else {
          finish(new Error(`下载不完整（${position}/${spec.size}）`));
        }
      });

      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: { Range: `bytes=${have}-` },
        connectTimeout: 30000,
        // readTimeout 管的是整个响应体，3.4 GB 必须放开；卡死由上面的看门狗兜底
        readTimeout: 86400000
      };
      request.requestInStream(url, options).catch((err: BusinessError) => {
        finish(new Error(`请求失败 ${err.code}：${err.message}`));
      });
    }).catch((err: Error) => {
      // 服务端不支持续传时已经从零重新开始
      if (err.message === RESET && !this.cancelled) {
        return this.fetch(url, partPath, spec, status, doneBytes, onStatus);
      }
      throw err;
    });
  }

  private async sha256File(path: string, status: DownloadStatus, doneBytes: number,
    onStatus: (status: DownloadStatus) => void): Promise<string> {
    const md = cryptoFramework.createMd('SHA256');
    const size = fs.statSync(path).size;
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    const chunk = new ArrayBuffer(HASH_CHUNK);
    let offset = 0;
    try {
      while (offset < size) {
        const n = fs.readSync(file.fd, chunk, { offset: offset, length: HASH_CHUNK });
        if (n <= 0) {
          break;
        }
        const blob: cryptoFramework.DataBlob = { data: new Uint8Array(n === HASH_CHUNK ? chunk : chunk.slice(0, n)) };
        await md.update(blob);
        offset += n;
        status.stage = 'verify';
        status.received = doneBytes + offset;
        onStatus(status);
      }
    } finally {
      fs.closeSync(file);
    }
    const digest = await md.digest();
    return toHex(digest.data);
  }
}
