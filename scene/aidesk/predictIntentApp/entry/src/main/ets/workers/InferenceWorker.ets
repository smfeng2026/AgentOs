// 常驻推理 worker：load 预加载模型（一次），run 流式生成 + V5.1 协议守卫 + 失败样本定向重试 rp1.1
import { worker, ThreadWorkerGlobalScope, MessageEvents } from '@kit.ArkTS';
import native from 'libpredictintent.so';
import { parsePrediction, RETRY_SUFFIX, ParseResult } from '../service/JsonGuard';
import { InferStats, WorkerRunMsg, ChatMsg } from '../model/Types';

const wp: ThreadWorkerGlobalScope = worker.workerPort;

// 守卫重试参数（docs/输入输出协议优化方案.md §8.4）：只对失败样本加惩罚，成功样本不动
const RETRY_REPETITION_PENALTY = 1.1;

wp.onmessage = (e: MessageEvents): void => {
  const msg = e.data as WorkerRunMsg;
  if (msg.cmd === 'load') {
    const ok = native.init(msg.modelDir, msg.reuseKv);
    wp.postMessage({
      type: 'loaded',
      message: ok ? '' : '模型加载失败: ' + native.lastError(),
      text: ok ? native.kvInfo() : ''
    });
    return;
  }
  if (msg.cmd !== 'run') {
    return;
  }
  try {
    if (!native.init(msg.modelDir, msg.reuseKv)) {
      wp.postMessage({ type: 'error', message: '模型加载失败: ' + native.lastError() });
      return;
    }
    const modelInput: Object = JSON.parse(msg.modelInputJson) as Object;
    const onToken = (chunk: string): void => {
      wp.postMessage({ type: 'token', text: chunk });
    };

    let statsJson = native.generate(msg.messages, msg.maxTokens, onToken);
    let stats = JSON.parse(statsJson) as InferStats;
    let result: ParseResult = parsePrediction(stats.text, modelInput);
    let retries = 0;
    let finalRaw = stats.text;

    if (result.restored === null) {
      // 定向重试：带坏输出 + 提醒，并开启 repetition penalty（MNN greedy 默认跳过惩罚步）
      const base = JSON.parse(msg.messages) as ChatMsg[];
      const retryMsgs: ChatMsg[] = [];
      for (const m of base) {
        retryMsgs.push(m);
      }
      retryMsgs.push({ role: 'assistant', content: stats.text });
      retryMsgs.push({ role: 'user', content: RETRY_SUFFIX });
      retries = 1;
      statsJson = native.generate(JSON.stringify(retryMsgs), msg.maxTokens, onToken, RETRY_REPETITION_PENALTY);
      stats = JSON.parse(statsJson) as InferStats;
      const retryResult: ParseResult = parsePrediction(stats.text, modelInput);
      if (retryResult.restored !== null) {
        result = retryResult;
        finalRaw = stats.text;
      }
    }

    const normalizeCount = result.stats.dup_removed + result.stats.multi_relation_resolved
      + result.stats.extra_top_level_rel_ignored;
    wp.postMessage({
      type: 'done',
      raw: finalRaw,
      derivedJson: result.derived !== null ? JSON.stringify(result.derived) : '',
      parsedJson: result.restored !== null ? JSON.stringify(result.restored) : '',
      statsJson: statsJson,
      retries: retries,
      reason: result.reason,
      normalizeCount: normalizeCount,
      demoted: result.demoted,
      message: '',
      text: ''
    });
  } catch (err) {
    wp.postMessage({ type: 'error', message: '推理异常: ' + String(err) });
  }
};