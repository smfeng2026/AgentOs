// 模型与媒体文件在应用沙箱里的位置。
// 权重通过 scripts/deploy_models.sh 推到 filesDir，或在应用内下载。
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

export const MODEL_FILE: string = 'gemma-4-E2B-it-Q4_0.gguf';
export const MMPROJ_FILE: string = 'mmproj-gemma-4-E2B-it-Q8_0.gguf';
export const MODEL_BYTES: number = 2841481184;
export const MMPROJ_BYTES: number = 557368096;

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
