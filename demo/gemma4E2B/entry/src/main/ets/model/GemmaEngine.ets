// libgemma.so 的 ArkTS 封装：统一错误类型，其余直接透传。
import gemma from 'libgemma.so';
import { LoadConfig, ModelInfo, TurnRequest, TurnStats } from 'libgemma.so';

interface NativeError {
  code?: string;
  message?: string;
}

// code: CANCELLED | BUSY | NOT_LOADED | INVALID_ARG | ENGINE
export class GemmaError extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.name = 'GemmaError';
    this.code = code;
  }

  static wrap(e: Object | null | undefined): GemmaError {
    if (e instanceof GemmaError) {
      return e;
    }
    const native = e as NativeError | null | undefined;
    const code: string = native?.code ?? 'ENGINE';
    const message: string = native?.message ?? `${e}`;
    return new GemmaError(code, message);
  }
}

export class GemmaEngine {
  static async load(config: LoadConfig,
    onProgress?: (stage: string, value: number) => void): Promise<ModelInfo> {
    try {
      return await gemma.load(config, onProgress);
    } catch (e) {
      throw GemmaError.wrap(e as Object);
    }
  }

  static async generate(request: TurnRequest,
    onToken: (piece: string, thinking: boolean) => void): Promise<TurnStats> {
    try {
      return await gemma.generate(request, onToken);
    } catch (e) {
      throw GemmaError.wrap(e as Object);
    }
  }

  static cancel(): void {
    gemma.cancel();
  }

  static async reset(): Promise<void> {
    try {
      await gemma.reset();
    } catch (e) {
      throw GemmaError.wrap(e as Object);
    }
  }

  static isLoaded(): boolean {
    return gemma.isLoaded();
  }

  static info(): ModelInfo | undefined {
    return gemma.getInfo();
  }

  static setSystemPrompt(prompt: string): void {
    gemma.setSystemPrompt(prompt);
  }
}
