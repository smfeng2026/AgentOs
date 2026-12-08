// 双实现一致性测试：把 ArkTS 的 CompactProtocol 转译为 JS，跑 Python 生成的 golden 向量。
// 用法（DevEco 自带 node）：node scripts/test_protocol_node.js
const fs = require('fs');
const path = require('path');
const os = require('os');

const APP = path.resolve(__dirname, '..');
const TSC_DIR = '/Applications/DevEco-Studio.app/Contents/tools/hvigor/hvigor/node_modules/typescript';
const ts = require(TSC_DIR);

const srcPath = path.join(APP, 'entry/src/main/ets/service/CompactProtocol.ets');
const src = fs.readFileSync(srcPath, 'utf8');
const js = ts.transpileModule(src, {
  compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS },
}).outputText;

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'pi-proto-'));
const jsPath = path.join(tmp, 'CompactProtocol.js');
fs.writeFileSync(jsPath, js);
const proto = require(jsPath);

const vectorsFile = JSON.parse(fs.readFileSync(path.join(APP, 'tests/protocol_vectors.json'), 'utf8'));

function norm(v) {
  return JSON.stringify(v);
}

let pass = 0;
const failures = [];
for (const v of vectorsFile.vectors) {
  const mi = v.model_input;
  try {
    const compact = proto.compressInput(mi);
    if (norm(compact) !== norm(v.compact_input)) {
      failures.push(`${v.sample_id}: compress mismatch`);
      continue;
    }
    const stats = proto.newRestoreStats();
    const restored = proto.restoreOutput(v.derived_output, mi, stats);
    // 与 Python 一致：还原结果应逐字段等于 Python 还原结果
    if (norm(restored) !== norm(v.restored_output)) {
      failures.push(`${v.sample_id}: restore mismatch`);
      continue;
    }
    const nStats = stats.dup_removed + stats.multi_relation_resolved + stats.extra_top_level_rel_ignored;
    if (nStats !== 0) {
      failures.push(`${v.sample_id}: unexpected normalization ${nStats}`);
      continue;
    }
    pass++;
  } catch (e) {
    failures.push(`${v.sample_id}: ${e.message}`);
  }
}

console.log(`protocol vectors: ${pass}/${vectorsFile.vectors.length} passed`);
if (failures.length) {
  console.log(failures.join('\n'));
  process.exit(1);
}

// ---- 守卫边界用例（与 compact_protocol.py 行为逐条对齐）--------------------------------------
const v0 = vectorsFile.vectors[0];
const mi0 = v0.model_input;
const ids0 = mi0.events.map((e) => e.event_id);
const baseIntent = () => ({
  intent_id: 'i001', intent_name: 'x', category: 'work', purpose: 'meeting',
  status: 'confirmed', confidence_level: 'high',
});
const edge = [];
function expectOk(name, derived, check) {
  try {
    const stats = proto.newRestoreStats();
    const out = proto.restoreOutput(derived, mi0, stats);
    const r = check ? check(out, stats) : null;
    edge.push(r === null ? `${name}: OK` : `${name}: FAIL(${r})`);
  } catch (e) {
    edge.push(`${name}: UNEXPECTED THROW(${e.message})`);
  }
}
function expectThrow(name, derived) {
  try {
    proto.restoreOutput(derived, mi0, proto.newRestoreStats());
    edge.push(`${name}: FAIL(no throw)`);
  } catch (e) {
    edge.push(`${name}: OK`);
  }
}

// 1) 纯 v5.0 顶层 rel（无意图内 rel）→ 必须硬拒绝
expectThrow('legacy_top_level_rel', {
  intents: [Object.assign(baseIntent(), { rel: {} })],
  rel: { i001: { s: [ids0[0]] } },
});
// 2) 杂交：意图内 rel 存在 + 多余顶层 rel → 忽略并计数
expectOk('hybrid_ignored', {
  intents: [Object.assign(baseIntent(), { rel: { s: [ids0[0]] } })],
  rel: { i001: { s: [ids0[0]] } },
}, (out, st) => (st.extra_top_level_rel_ignored === 1 ? null : 'no count'));
// 3) rel 列表重复 id → 去重计数
expectOk('dup_in_list', {
  intents: [Object.assign(baseIntent(), { rel: { s: [ids0[0], ids0[0]] } })],
}, (out, st) => (st.dup_removed === 1 && out.event_labels[0].relation === 'supporting' ? null : 'bad dedup'));
// 4) 同意图多关系（s + r）→ 取强 s
expectOk('multi_relation', {
  intents: [Object.assign(baseIntent(), { rel: { s: [ids0[0]], r: [ids0[0]] } })],
}, (out, st) => (st.multi_relation_resolved === 1
  && out.event_labels[0].relation === 'supporting'
  && out.intents[0].related_interest_event_ids.length === 0 ? null : 'bad resolve'));
// 5) 引用不存在的事件 → 硬拒绝
expectThrow('unknown_event', {
  intents: [Object.assign(baseIntent(), { rel: { s: ['e999'] } })],
});
// 6) 缺少元信息字段 → 硬拒绝
expectThrow('missing_meta', { intents: [{ intent_id: 'i001', rel: {} }] });
// 7) 事实引用未知事件 → 硬拒绝
expectThrow('fact_unknown_src', {
  intents: [Object.assign(baseIntent(), {
    rel: { s: [ids0[0]] },
    confirmed_facts: [{ fact: 'f', src: ['e999'] }],
  })],
});

const edgeFail = edge.filter((x) => !x.endsWith('OK'));
console.log(`guard edge cases: ${edge.length - edgeFail.length}/${edge.length} passed`);
if (edgeFail.length) {
  console.log(edgeFail.join('\n'));
  process.exit(1);
}

// ---- 证据-action 降级修复层：与服务器 Python 实现逐条比对 -------------------------------------
const repairFile = JSON.parse(fs.readFileSync(path.join(APP, 'tests/repair_vectors.json'), 'utf8'));
let rPass = 0;
const rFail = [];
for (const v of repairFile.vectors) {
  try {
    const r = proto.enforceEvidenceActionRules(v.restored, v.model_input);
    if (r.demoted !== v.demoted) {
      rFail.push(`${v.sample_id}: demoted ${r.demoted} != ${v.demoted}`);
      continue;
    }
    if (norm(r.prediction) !== norm(v.expected)) {
      rFail.push(`${v.sample_id}: prediction mismatch`);
      continue;
    }
    rPass++;
  } catch (e) {
    rFail.push(`${v.sample_id}: ${e.message}`);
  }
}
console.log(`evidence-action repair: ${rPass}/${repairFile.vectors.length} passed`);
if (rFail.length) {
  console.log(rFail.join('\n'));
  process.exit(1);
}
console.log('OK — ArkTS 与 Python 协议实现一致（压缩 + 还原 + 归一计数 + 守卫边界 + 证据-action 降级）。');