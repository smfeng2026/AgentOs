// libgemma.so 的 ArkTS 类型声明
export interface LoadConfig {
  modelPath: string;
  mmprojPath?: string;
  nCtx?: number;
  nThreads?: number;
  nBatch?: number;
  imageMinTokens?: number;
  imageMaxTokens?: number;
  useGpu?: boolean;
}

export interface ModelInfo {
  desc: string;
  nParams: number;
  sizeBytes: number;
  nCtx: number;
  nCtxTrain: number;
  gpu: boolean;
  vision: boolean;
  audio: boolean;
  audioSampleRate: number;
  chatTemplate: string;
}

export interface MediaInput {
  path: string;
  timestampMs?: number;
}

export interface TurnRequest {
  text: string;
  images?: MediaInput[];
  video?: boolean;
  audios?: string[];
  nPredict?: number;
  temp?: number;
  topP?: number;
  topK?: number;
  thinking?: boolean;
}

export interface TurnStats {
  promptTokens: number;
  generatedTokens: number;
  mediaTokens: number;
  turnsDropped: number;
  prefillMs: number;
  firstTokenMs: number;
  decodeMs: number;
  cancelled: boolean;
  answer: string;
  thinking: string;
}

export const load: (config: LoadConfig, onProgress?: (stage: string, value: number) => void) => Promise<ModelInfo>;
export const generate: (request: TurnRequest, onToken: (piece: string, thinking: boolean) => void) => Promise<TurnStats>;
export const cancel: () => void;
export const reset: () => Promise<void>;
export const unload: () => Promise<void>;
export const getInfo: () => ModelInfo | undefined;
export const isLoaded: () => boolean;
export const setSystemPrompt: (prompt: string) => void;
