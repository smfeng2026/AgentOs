// 常驻推理 worker：load 预加载模型（一次），run 流式生成 + schema guard + 一次重试
import { worker, ThreadWorkerGlobalScope, MessageEvents } from '@kit.ArkTS';
import native from 'libpredictintent.so';
import { extractPrediction, RETRY_SUFFIX } from '../service/JsonGuard';
import { InferStats, WorkerRunMsg, ChatMsg } from '../model/Types';

const wp: ThreadWorkerGlobalScope = worker.workerPort;

wp.onmessage = (e: MessageEvents): void => {
  const msg = e.data as WorkerRunMsg;
  if (msg.cmd === 'load') {
    const ok = native.init(msg.modelDir);
    wp.postMessage({ type: 'loaded', message: ok ? '' : '模型加载失败: ' + native.lastError() });
    return;
  }
  if (msg.cmd !== 'run') {
    return;
  }
  try {
    if (!native.init(msg.modelDir)) {
      wp.postMessage({ type: 'error', message: '模型加载失败: ' + native.lastError() });
      return;
    }
    const onToken = (chunk: string): void => {
      wp.postMessage({ type: 'token', text: chunk });
    };
    let statsJson = native.generate(msg.messages, msg.maxTokens, onToken);
    let stats = JSON.parse(statsJson) as InferStats;
    let parsed = extractPrediction(stats.text);
    let retries = 0;
    let finalRaw = stats.text;
    if (parsed === null) {
      const base = JSON.parse(msg.messages) as ChatMsg[];
      const retryMsgs: ChatMsg[] = [];
      for (const m of base) {
        retryMsgs.push(m);
      }
      retryMsgs.push({ role: 'assistant', content: stats.text });
      retryMsgs.push({ role: 'user', content: RETRY_SUFFIX });
      retries = 1;
      statsJson = native.generate(JSON.stringify(retryMsgs), msg.maxTokens, onToken);
      stats = JSON.parse(statsJson) as InferStats;
      const parsed2 = extractPrediction(stats.text);
      if (parsed2 !== null) {
        parsed = parsed2;
        finalRaw = stats.text;
      }
    }
    wp.postMessage({
      type: 'done',
      raw: finalRaw,
      parsedJson: parsed !== null ? JSON.stringify(parsed) : '',
      statsJson: statsJson,
      retries: retries,
      message: '',
      text: ''
    });
  } catch (err) {
    wp.postMessage({ type: 'error', message: '推理异常: ' + String(err) });
  }
};