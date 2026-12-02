// JSON schema guard：与 model_eval postprocess 同策略（围栏剥离 + 深度扫描 + 尾逗号修复）
import { GoldLabel } from '../model/Types';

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
    if (text[start] !== '{') {
      continue;
    }
    let depth = 0;
    let inStr = false;
    let esc = false;
    for (let i = start; i < text.length; i++) {
      const ch = text[i];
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

function isPrediction(obj: Object | null): boolean {
  if (obj === null) {
    return false;
  }
  const rec = obj as Record<string, Object>;
  return Array.isArray(rec['intents']) && Array.isArray(rec['event_labels']);
}

// 返回结构化预测；失败返回 null
export function extractPrediction(raw: string): GoldLabel | null {
  const text = stripFences(raw);
  try {
    const direct = JSON.parse(text) as Object;
    if (isPrediction(direct)) {
      return direct as GoldLabel;
    }
  } catch (e) {
    // fallthrough
  }
  const scanned = scanObject(text);
  if (isPrediction(scanned)) {
    return scanned as GoldLabel;
  }
  const repaired = scanObject(text.replace(/,(\s*[}\]])/g, '$1'));
  if (isPrediction(repaired)) {
    return repaired as GoldLabel;
  }
  return null;
}

export const RETRY_SUFFIX = '你上一条输出不是合法 JSON。请只输出一个符合 system 提示结构的 JSON 对象，不要输出任何其他文本。';