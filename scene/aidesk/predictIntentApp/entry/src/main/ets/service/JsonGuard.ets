// JSON schema guard（V5.1 协议）：围栏剥离 + 深度扫描 + 尾逗号修复 + 协议还原
// 与 model_eval postprocess / 6h compact_protocol.py 同策略：结构不合法即算格式失败，不静默补全。
import { GoldLabel } from '../model/Types';
import { isDerivedOutput, restoreOutput, RestoreStats, newRestoreStats, enforceEvidenceActionRules } from './CompactProtocol';

function stripFences(text: string): string {
  let t = text.trim();
  if (t.startsWith('```')) {
    t = t.replace(/^```(?:json)?\s*/, '');
    t = t.replace(/\s*```$/, '');
  }
  return t;
}

function scanObject(text: string): Object | null {
  for (let start = 0; start < text.length; start++) {
    if (text.charAt(start) !== '{') {
      continue;
    }
    let depth = 0;
    let inStr = false;
    let esc = false;
    for (let i = start; i < text.length; i++) {
      const ch = text.charAt(i);
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch === '\\') {
          esc = true;
        } else if (ch === '"') {
          inStr = false;
        }
        continue;
      }
      if (ch === '"') {
        inStr = true;
      } else if (ch === '{') {
        depth++;
      } else if (ch === '}') {
        depth--;
        if (depth === 0) {
          try {
            return JSON.parse(text.substring(start, i + 1)) as Object;
          } catch (e) {
            break;
          }
        }
      }
    }
  }
  return null;
}

/** 从原始输出里抠出 V5.1 派生式对象；失败返回 null。 */
export function extractDerived(raw: string): Object | null {
  const text = stripFences(raw);
  try {
    const direct = JSON.parse(text) as Object;
    if (isDerivedOutput(direct)) {
      return direct;
    }
  } catch (e) {
    // fallthrough
  }
  const scanned = scanObject(text);
  if (isDerivedOutput(scanned)) {
    return scanned;
  }
  const repaired = scanObject(text.replace(/,(\s*[}\]])/g, '$1'));
  if (isDerivedOutput(repaired)) {
    return repaired;
  }
  return null;
}

export interface ParseResult {
  derived: Object | null;      // 模型原始派生式输出（未还原）
  restored: GoldLabel | null;  // 还原 + 证据-action 修复后的完整业务 JSON；null 表示失败
  reason: string;              // 失败原因（空表示成功）
  stats: RestoreStats;         // 归一计数（可审计）
  demoted: number;             // 证据-action 降级计数（可审计）
}

/** 解析 + 还原 + 证据-action 修复一步到位（与服务器 finalize_record 同序）。 */
export function parsePrediction(raw: string, modelInput: Object): ParseResult {
  const stats = newRestoreStats();
  const derived = extractDerived(raw);
  if (derived === null) {
    return { derived: null, restored: null, reason: 'JSON 结构不符合 V5.1 协议', stats: stats, demoted: 0 };
  }
  try {
    const restored = restoreOutput(derived, modelInput, stats) as Object;
    const repair = enforceEvidenceActionRules(restored, modelInput);
    return { derived: derived, restored: repair.prediction as GoldLabel, reason: '', stats: stats, demoted: repair.demoted };
  } catch (e) {
    const msg = e instanceof Error ? (e as Error).message : String(e);
    return { derived: derived, restored: null, reason: '还原失败: ' + msg, stats: stats, demoted: 0 };
  }
}

export const RETRY_SUFFIX = '你上一条输出不是合法 JSON。请只输出一个符合 system 提示结构的 JSON 对象，不要输出任何其他文本。';