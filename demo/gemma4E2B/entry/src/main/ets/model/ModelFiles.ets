// 模型与媒体文件在应用沙箱里的位置。
// 权重通过 scripts/deploy_models.sh 推到 filesDir，或在应用内下载。
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

// Google 官方 QAT 权重（量化感知训练），比事后量化的 ggml-org 版本质量好
// 文本：Google 官方 QAT（量化感知训练），同 4-bit 下质量优于事后量化
export const MODEL_FILE: string = 'gemma-4-E2B_q4_0-it.gguf';
export const MODEL_BYTES: number = 3349516256;
// 视觉/音频投影器：用 Q8_0 而不是官方 BF16。BF16 在 CPU 上没有 int8 点积，
// 实测视觉预填充 61 s，Q8_0 只要 6 s；投影器很小，量化损失可忽略。
export const MMPROJ_FILE: string = 'mmproj-gemma-4-E2B-it-Q8_0.gguf';
export const MMPROJ_BYTES: number = 557368096;

// 旧版权重文件名：换成 QAT 后要删掉，否则白占 3.4 GB
export const LEGACY_FILES: string[] = [
  'gemma-4-E2B-it-Q4_0.gguf',
  'gemma-4-E2B-it-mmproj.gguf'
];

export class ModelStatus {
  modelExists: boolean = false;
  mmprojExists: boolean = false;
  modelBytes: number = 0;
  mmprojBytes: number = 0;
}

export class ModelFiles {
  static modelPath(context: common.Context): string {
    return `${context.filesDir}/${MODEL_FILE}`;
  }

  static mmprojPath(context: common.Context): string {
    return `${context.filesDir}/${MMPROJ_FILE}`;
  }

  static status(context: common.Context): ModelStatus {
    const status = new ModelStatus();
    const model = ModelFiles.modelPath(context);
    const mmproj = ModelFiles.mmprojPath(context);
    if (fs.accessSync(model)) {
      status.modelBytes = fs.statSync(model).size;
      status.modelExists = status.modelBytes === MODEL_BYTES;
    }
    if (fs.accessSync(mmproj)) {
      status.mmprojBytes = fs.statSync(mmproj).size;
      status.mmprojExists = status.mmprojBytes === MMPROJ_BYTES;
    }
    return status;
  }

  static mediaDir(context: common.Context): string {
    const dir = `${context.filesDir}/media`;
    if (!fs.accessSync(dir)) {
      fs.mkdirSync(dir, true);
    }
    return dir;
  }

  static newMediaPath(context: common.Context, prefix: string, ext: string): string {
    return `${ModelFiles.mediaDir(context)}/${prefix}-${Date.now()}.${ext}`;
  }

  // 清掉旧版权重，返回释放的字节数
  static removeLegacy(context: common.Context): number {
    let freed = 0;
    for (let i = 0; i < LEGACY_FILES.length; i++) {
      const path = `${context.filesDir}/${LEGACY_FILES[i]}`;
      if (fs.accessSync(path)) {
        const size = fs.statSync(path).size;
        try {
          fs.unlinkSync(path);
          freed += size;
        } catch (e) {
          // 删不掉就留着，不影响新权重
        }
      }
    }
    return freed;
  }

  static remove(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (e) {
      // 清理失败不影响主流程
    }
  }
}
