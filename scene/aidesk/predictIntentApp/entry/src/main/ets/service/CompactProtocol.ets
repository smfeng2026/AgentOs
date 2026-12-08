// V5.1 协议端侧实现 —— 与 6h_cross_app_intent/src/compact_protocol.py 逐字对齐。
// 输入：业务 model_input → 短键 JSON（win/ev/id/t/app/act/c[/hist]）
// 输出：派生式 JSON（rel 在意图内，s/r/c 分组）→ 无损还原为完整业务 JSON
// 证据：docs/输入输出协议优化方案.md §2.2.2；golden 向量见 tests/protocol_vectors.json

export const PROTOCOL_VERSION: string = 'v5.1';

const REL_CODES: Record<string, string> = {
  'supporting': 's',
  'related_interest': 'r',
  'contradicting': 'c'
};
const CODE_REL: Record<string, string> = { 's': 'supporting', 'r': 'related_interest', 'c': 'contradicting' };
const META_KEYS: string[] = ['intent_id', 'intent_name', 'category', 'purpose', 'status', 'confidence_level'];
const ID_LISTS: string[][] = [['supporting_event_ids', 's'], ['related_interest_event_ids', 'r'], ['contradicting_event_ids', 'c']];

// ---- 通用取值助手 --------------------------------------------------------------------------------

function asRecord(v: Object | null | undefined): Record<string, Object> | null {
  if (v === null || v === undefined) {
    return null;
  }
  if (typeof v === 'object' && !Array.isArray(v)) {
    return v as Record<string, Object>;
  }
  return null;
}

function asArray(v: Object | null | undefined): Object[] | null {
  if (v === null || v === undefined) {
    return null;
  }
  return Array.isArray(v) ? v as Object[] : null;
}

function asString(v: Object | null | undefined): string | null {
  return typeof v === 'string' ? v as string : null;
}

export class ProtocolError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ProtocolError';
  }
}

// ---- 时间工具：只用字符串切片/日历日差，避免 Date 的时区换算 --------------------------------------

interface TsParts {
  date: string;   // YYYY-MM-DD
  clock: string;  // HH:MM[:SS]
  tz: string;     // +HH:MM
}

function parseTs(ts: string): TsParts {
  // 形如 2026-12-03T18:20:00+08:00
  if (ts.length < 19 || ts.charAt(10) !== 'T') {
    throw new ProtocolError('unsupported timestamp format: ' + ts);
  }
  return { date: ts.substring(0, 10), clock: ts.substring(11, 19), tz: ts.substring(19) };
}

function fmtClock(clock: string): string {
  // 秒为 0 时省略秒
  return clock.substring(6, 8) === '00' ? clock.substring(0, 5) : clock.substring(0, 8);
}

function dayNumber(date: string): number {
  const y = Number.parseInt(date.substring(0, 4), 10);
  const m = Number.parseInt(date.substring(5, 7), 10);
  const d = Number.parseInt(date.substring(8, 10), 10);
  return Math.floor(Date.UTC(y, m - 1, d) / 86400000);
}

function stripApp(app: string): string {
  if (!app.endsWith('_app')) {
    throw new ProtocolError('app ' + app + ' violates the _app suffix invariant');
  }
  return app.substring(0, app.length - 4);
}

// ---- 输入压缩 ------------------------------------------------------------------------------------

export function compressInput(modelInput: Object): Record<string, Object> {
  const mi = asRecord(modelInput);
  if (mi === null) {
    throw new ProtocolError('model_input must be an object');
  }
  const win = asRecord(mi['window']);
  if (win === null) {
    throw new ProtocolError('missing window');
  }
  const startStr = asString(win['start']);
  const endStr = asString(win['end']);
  if (startStr === null || endStr === null) {
    throw new ProtocolError('window.start/end must be strings');
  }
  const s = parseTs(startStr);
  const e = parseTs(endStr);
  const d0 = dayNumber(s.date);
  const endOff = dayNumber(e.date) - d0;
  if (endOff < 0) {
    throw new ProtocolError('window end precedes start date');
  }
  const winStr = s.date + ' ' + fmtClock(s.clock) + '-' + fmtClock(e.clock)
    + (endOff > 0 ? '+' + endOff + 'd' : '') + s.tz;

  const evsRaw = asArray(mi['events']);
  if (evsRaw === null) {
    throw new ProtocolError('events must be an array');
  }
  const evs: Object[] = [];
  for (const item of evsRaw) {
    const ev = asRecord(item);
    if (ev === null) {
      throw new ProtocolError('event must be an object');
    }
    const id = asString(ev['event_id']);
    const ts = asString(ev['timestamp']);
    const app = asString(ev['app']);
    const act = asString(ev['action']);
    if (id === null || ts === null || app === null || act === null) {
      throw new ProtocolError('event missing event_id/timestamp/app/action');
    }
    const t = parseTs(ts);
    const off = dayNumber(t.date) - d0;
    if (off < 0) {
      throw new ProtocolError('event ' + id + ' precedes window start date');
    }
    const rec: Record<string, Object> = {
      'id': id,
      't': fmtClock(t.clock) + (off > 0 ? '+' + off + 'd' : ''),
      'app': stripApp(app),
      'act': act
    };
    const content = asRecord(ev['content']);
    if (content !== null && Object.keys(content).length > 0) {
      rec['c'] = content;
    }
    evs.push(rec);
  }
  const out: Record<string, Object> = { 'win': winStr, 'ev': evs };
  const hist = asArray(mi['history_intents']);
  if (hist !== null && hist.length > 0) {
    out['hist'] = hist;
  }
  return out;
}

export function compactJson(obj: Object): string {
  return JSON.stringify(obj);
}

// ---- 输出还原（无损，可审计归一）-----------------------------------------------------------------

export interface RestoreStats {
  dup_removed: number;
  multi_relation_resolved: number;
  extra_top_level_rel_ignored: number;
}

export interface FactRow {
  fact: Object;
  source_event_ids: string[];
}

export interface EventLabelRow {
  event_id: string;
  relation: string;
  intent_ids: string[];
}

export interface GlobalObs {
  intent_count: number;
  unrelated_event_count: number;
}

export interface BusinessOutput {
  intents: Object[];
  event_labels: EventLabelRow[];
  unrelated_event_ids: string[];
  global_observations: GlobalObs;
}

export function newRestoreStats(): RestoreStats {
  return { dup_removed: 0, multi_relation_resolved: 0, extra_top_level_rel_ignored: 0 };
}

export function restoreOutput(derived: Object, modelInput: Object, stats: RestoreStats): BusinessOutput {
  const d = asRecord(derived);
  if (d === null) {
    throw new ProtocolError('output must be a JSON object');
  }
  const intentsIn = asArray(d['intents']);
  if (intentsIn === null || intentsIn.length === 0) {
    throw new ProtocolError('intents must be a non-empty list');
  }
  const mi = asRecord(modelInput);
  if (mi === null) {
    throw new ProtocolError('model_input must be an object');
  }
  const evsRaw = asArray(mi['events']);
  if (evsRaw === null) {
    throw new ProtocolError('events must be an array');
  }
  const ids: string[] = [];
  for (const item of evsRaw) {
    const ev = asRecord(item);
    const id = ev !== null ? asString(ev['event_id']) : null;
    if (id === null) {
      throw new ProtocolError('event missing event_id');
    }
    ids.push(id);
  }
  const idset = new Set<string>(ids);

  // 意图元信息与 id 唯一性
  const iids: string[] = [];
  for (const item of intentsIn) {
    const it = asRecord(item);
    if (it === null) {
      throw new ProtocolError('intent must be an object');
    }
    for (const k of META_KEYS) {
      if (it[k] === undefined || it[k] === null) {
        throw new ProtocolError('intent missing field ' + k);
      }
    }
    const iid = asString(it['intent_id']);
    if (iid === null) {
      throw new ProtocolError('intent_id must be a string');
    }
    iids.push(iid);
  }
  if (new Set<string>(iids).size !== iids.length) {
    throw new ProtocolError('duplicate intent_id');
  }

  // 顶层 rel：v5.1 要求 rel 在意图内；杂交输出（顶层 + 意图内）忽略顶层并计数
  if (d['rel'] !== undefined) {
    let hasInner = false;
    for (const item of intentsIn) {
      const it = asRecord(item);
      const inner = it !== null ? asRecord(it['rel']) : null;
      if (inner !== null && Object.keys(inner).length > 0) {
        hasInner = true;
        break;
      }
    }
    if (!hasInner) {
      throw new ProtocolError('v5.1 expects rel inside each intent, not top-level');
    }
    stats.extra_top_level_rel_ignored += 1;
  }

  // 关系分组：去重 + 同意图多关系取强（s > c > r）
  const relByIntent: Map<string, Map<string, string[]>> = new Map<string, Map<string, string[]>>();
  for (const item of intentsIn) {
    const it = asRecord(item) as Record<string, Object>;
    const iid = it['intent_id'] as string;
    const groupsRaw = it['rel'];
    const groups = groupsRaw === undefined ? null : asRecord(groupsRaw);
    if (groupsRaw !== undefined && groups === null) {
      throw new ProtocolError('rel of ' + iid + ' must be an object');
    }
    const g: Map<string, string[]> = new Map<string, string[]>();
    if (groups !== null) {
      for (const code of Object.keys(groups)) {
        if (CODE_REL[code] === undefined) {
          throw new ProtocolError('unknown relation code ' + code);
        }
        const lstRaw = groups[code];
        const lst = lstRaw === undefined ? null : asArray(lstRaw);
        if (lst === null) {
          throw new ProtocolError('rel[' + iid + '].' + code + ' must be a list');
        }
        const seen = new Set<string>();
        const dedup: string[] = [];
        for (const e of lst) {
          const eid = asString(e);
          if (eid === null) {
            throw new ProtocolError('rel event id must be a string');
          }
          if (!idset.has(eid)) {
            throw new ProtocolError('rel references unknown event ' + eid);
          }
          if (seen.has(eid)) {
            stats.dup_removed += 1;
            continue;
          }
          seen.add(eid);
          dedup.push(eid);
        }
        g.set(code, dedup);
      }
    }
    // s > c > r 取强
    const owner: Map<string, string> = new Map<string, string>();
    for (const code of ['s', 'c', 'r']) {
      const lst = g.get(code);
      if (lst === undefined) {
        continue;
      }
      const kept: string[] = [];
      for (const eid of lst) {
        if (owner.has(eid)) {
          stats.multi_relation_resolved += 1;
        } else {
          owner.set(eid, code);
          kept.push(eid);
        }
      }
      g.set(code, kept);
    }
    const nonEmpty: Map<string, string[]> = new Map<string, string[]>();
    g.forEach((lst: string[], code: string) => {
      if (lst.length > 0) {
        nonEmpty.set(code, lst);
      }
    });
    relByIntent.set(iid, nonEmpty);
  }

  // 事件 → 关系/意图（意图声明顺序决定 intent_ids 顺序）
  const evRel: Map<string, string> = new Map<string, string>();
  const evIntents: Map<string, string[]> = new Map<string, string[]>();
  for (const iid of iids) {
    const groups = relByIntent.get(iid);
    if (groups === undefined) {
      continue;
    }
    groups.forEach((lst: string[], code: string) => {
      for (const eid of lst) {
        const prev = evRel.get(eid);
        if (prev !== undefined && prev !== code) {
          throw new ProtocolError('event ' + eid + ' has conflicting relations across intents');
        }
        evRel.set(eid, code);
        const arr = evIntents.get(eid);
        if (arr === undefined) {
          evIntents.set(eid, [iid]);
        } else {
          arr.push(iid);
        }
      }
    });
  }

  // 还原意图对象
  const intentsOut: Object[] = [];
  for (const item of intentsIn) {
    const it = asRecord(item) as Record<string, Object>;
    const iid = it['intent_id'] as string;
    const o: Record<string, Object> = {};
    for (const k of META_KEYS) {
      o[k] = it[k];
    }
    const groups = relByIntent.get(iid);
    for (const pair of ID_LISTS) {
      const key = pair[0];
      const code = pair[1];
      const lst = groups !== undefined ? groups.get(code) : undefined;
      o[key] = lst !== undefined ? lst : [];
    }
    for (const key of ['confirmed_facts', 'inferred_facts']) {
      const factsRaw = asArray(it[key]);
      const facts: FactRow[] = [];
      if (factsRaw !== null) {
        for (const f of factsRaw) {
          const fo = asRecord(f);
          if (fo === null || fo['fact'] === undefined) {
            throw new ProtocolError('malformed fact in ' + iid);
          }
          const srcRaw = fo['src'];
          const srcArr = srcRaw === undefined ? [] : asArray(srcRaw);
          if (srcArr === null) {
            throw new ProtocolError('fact src in ' + iid + ' must be a list');
          }
          const src: string[] = [];
          for (const s of srcArr) {
            const sid = asString(s);
            if (sid === null || !idset.has(sid)) {
              throw new ProtocolError('fact src in ' + iid + ' references unknown event');
            }
            src.push(sid);
          }
          facts.push({ fact: fo['fact'], source_event_ids: src });
        }
      }
      o[key] = facts;
    }
    const unk = asArray(it['unknown_information']);
    o['unknown_information'] = unk !== null ? unk : [];
    const conf = asArray(it['conflicts']);
    o['conflicts'] = conf !== null ? conf : [];
    intentsOut.push(o);
  }

  // 事件标签（输入顺序）与无关事件补集
  const labels: EventLabelRow[] = [];
  const unrelated: string[] = [];
  for (const eid of ids) {
    const code = evRel.get(eid);
    if (code !== undefined) {
      const owners = evIntents.get(eid);
      labels.push({
        event_id: eid,
        relation: CODE_REL[code],
        intent_ids: owners !== undefined ? owners : []
      });
    } else {
      labels.push({ event_id: eid, relation: 'unrelated', intent_ids: [] });
      unrelated.push(eid);
    }
  }
  return {
    intents: intentsOut,
    event_labels: labels,
    unrelated_event_ids: unrelated,
    global_observations: { intent_count: intentsOut.length, unrelated_event_count: unrelated.length }
  };
}

// ---- 结构判定：V5.1 派生式输出（intents + 每个意图 rel 对象）-------------------------------------

export function isDerivedOutput(obj: Object | null): boolean {
  const d = asRecord(obj);
  if (d === null) {
    return false;
  }
  const intents = asArray(d['intents']);
  if (intents === null || intents.length === 0) {
    return false;
  }
  for (const item of intents) {
    const it = asRecord(item);
    if (it === null || asString(it['intent_id']) === null) {
      return false;
    }
  }
  return true;
}

// ---- 证据-action 降级修复层（与服务器 compact_protocol.enforce_evidence_action_rules 对齐）------
// 可审计修复（非无损还原的一部分）：把「动作本身不可能成为决定性证据」的 supporting 事件降级为
// related_interest，并同步改写 event_labels。确定性、计数、绝不静默。动作集源自 V4.3 全量 2507 条
// gold 统计（这些动作从未作为 supporting 出现）。服务器在 finalize_record 里 restore 之后调用。

export const NEVER_SUPPORTING_ACTIONS: Set<string> = new Set<string>([
  'add_to_cart', 'add_to_study_list', 'apply_after_sale', 'browse_category', 'browse_content', 'browse_document',
  'check_availability', 'check_delivery', 'check_guide', 'check_history', 'check_reminder', 'check_result',
  'check_schedule', 'collect_course', 'comment', 'comment_document', 'compare', 'compare_appointment_slots',
  'compare_courses', 'compare_history', 'compose_email', 'create_checklist', 'create_draft', 'create_note',
  'delete_draft', 'draft', 'edit_note', 'listen', 'open_file', 'play',
  'post', 'practice', 'practice_record', 'read_article', 'read_document', 'receive_quote',
  'remove_from_cart', 'save_document', 'search', 'search_room', 'select_payment_method', 'select_session',
  'settings', 'setup_reminder', 'start_mock_exam', 'submit_version', 'track', 'update_address',
  'update_board', 'update_cart', 'update_content', 'update_draft', 'update_note', 'update_task',
  'update_task_board', 'update_training_plan', 'upload_file', 'upload_photo', 'upload_photos', 'verify_identity',
  'view_analysis', 'view_appointment', 'view_appointment_detail', 'view_bill_detail', 'view_bill_history', 'view_branch_detail',
  'view_cart', 'view_checklist', 'view_contact', 'view_course', 'view_course_detail', 'view_delivery_schedule',
  'view_detail', 'view_doc', 'view_doctor_schedule', 'view_document', 'view_draft', 'view_gear_guide',
  'view_hotel', 'view_inbox', 'view_item', 'view_menu', 'view_note', 'view_progress',
  'view_receipt', 'view_recent', 'view_refund_detail', 'view_refund_policy', 'view_refund_progress', 'view_refund_status',
  'view_reminder', 'view_requirements', 'view_reviews', 'view_room', 'view_route', 'view_seat_map',
  'view_sent', 'view_slot', 'view_task_board', 'view_traffic', 'view_train_detail', 'view_training_plan',
  'view_visit_notice', 'watch',
]);

export interface EvidenceRepairResult {
  prediction: Object;
  demoted: number;
}

function copyRecord(src: Record<string, Object>): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const k of Object.keys(src)) {
    out[k] = src[k];
  }
  return out;
}

export function enforceEvidenceActionRules(prediction: Object, modelInput: Object): EvidenceRepairResult {
  const pred = asRecord(prediction);
  const mi = asRecord(modelInput);
  if (pred === null || mi === null) {
    return { prediction: prediction, demoted: 0 };
  }
  const amap: Map<string, string> = new Map<string, string>();
  const evs = asArray(mi['events']);
  if (evs !== null) {
    for (const e of evs) {
      const er = asRecord(e);
      if (er !== null) {
        const id = asString(er['event_id']);
        const act = asString(er['action']);
        if (id !== null && act !== null) {
          amap.set(id, act);
        }
      }
    }
  }
  const intents = asArray(pred['intents']);
  if (intents === null) {
    return { prediction: prediction, demoted: 0 };
  }
  const demoted: Set<string> = new Set<string>();
  for (const item of intents) {
    const it = asRecord(item);
    if (it === null) {
      continue;
    }
    const sup = asArray(it['supporting_event_ids']);
    if (sup === null) {
      continue;
    }
    for (const e of sup) {
      const eid = asString(e);
      if (eid !== null && NEVER_SUPPORTING_ACTIONS.has(amap.get(eid) ?? '')) {
        demoted.add(eid);
      }
    }
  }
  if (demoted.size === 0) {
    return { prediction: prediction, demoted: 0 };
  }
  const newIntents: Object[] = [];
  for (const item of intents) {
    const it = asRecord(item);
    if (it === null) {
      newIntents.push(item);
      continue;
    }
    const ni = copyRecord(it);
    const sup = asArray(it['supporting_event_ids']) ?? [];
    const relExisting = asArray(it['related_interest_event_ids']) ?? [];
    const newSup: string[] = [];
    const newRel: string[] = [];
    for (const r of relExisting) {
      const rs = asString(r);
      if (rs !== null) {
        newRel.push(rs);
      }
    }
    const relSet = new Set<string>(newRel);
    for (const e of sup) {
      const eid = asString(e);
      if (eid === null) {
        continue;
      }
      if (demoted.has(eid)) {
        if (!relSet.has(eid)) {
          newRel.push(eid);
          relSet.add(eid);
        }
      } else {
        newSup.push(eid);
      }
    }
    ni['supporting_event_ids'] = newSup;
    ni['related_interest_event_ids'] = newRel;
    newIntents.push(ni);
  }
  const newLabels: Object[] = [];
  const labels = asArray(pred['event_labels']);
  if (labels !== null) {
    for (const l of labels) {
      const lr = asRecord(l);
      if (lr === null) {
        newLabels.push(l);
        continue;
      }
      const eid = asString(lr['event_id']);
      const rel = asString(lr['relation']);
      if (eid !== null && demoted.has(eid) && rel === 'supporting') {
        const nl = copyRecord(lr);
        nl['relation'] = 'related_interest';
        newLabels.push(nl);
      } else {
        newLabels.push(l);
      }
    }
  }
  const out = copyRecord(pred);
  out['intents'] = newIntents;
  if (labels !== null) {
    out['event_labels'] = newLabels;
  }
  return { prediction: out, demoted: demoted.size };
}