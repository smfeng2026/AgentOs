export const init: (modelDir: string, reuseKv?: boolean) => boolean;
export const generate: (messagesJson: string, maxTokens: number, onToken: (chunk: string) => void, repetitionPenalty?: number) => string;
export const release: () => void;
export const lastError: () => string;
export const kvInfo: () => string;