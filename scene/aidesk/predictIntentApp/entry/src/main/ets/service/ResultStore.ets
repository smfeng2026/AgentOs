// 最近一次推理结果（供完整输出页读取）
import { InferResult } from '../model/Types';

class ResultStoreClass {
  last: InferResult | null = null;

  set(result: InferResult): void {
    this.last = result;
  }
}

export const ResultStore = new ResultStoreClass();