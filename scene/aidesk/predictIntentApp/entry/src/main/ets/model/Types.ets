// 数据类型定义（与 6h 数据集 schema 对齐）

export interface SampleWindow {
  start: string;
  end: string;
  duration_hours: number;
}

export interface SampleEvent {
  event_id: string;
  timestamp: string;
  app: string;
  action: string;
  content: Record<string, Object>;
}

export interface ModelInput {
  sample_id: string;
  task: string;
  window: SampleWindow;
  history_intents: Object[];
  events: SampleEvent[];
}

export interface GoldFact {
  fact: string;
  source_event_ids: string[];
}

export interface GoldIntent {
  intent_id: string;
  intent_name: string;
  category: string;
  purpose: string;
  status: string;
  confidence_level: string;
  supporting_event_ids: string[];
  related_interest_event_ids: string[];
  contradicting_event_ids: string[];
  confirmed_facts: GoldFact[];
  inferred_facts: GoldFact[];
  unknown_information: string[];
  conflicts: Object[];
}

export interface EventLabel {
  event_id: string;
  relation: string;
  intent_ids: string[];
}

export interface GoldLabel {
  intents: GoldIntent[];
  event_labels: EventLabel[];
  unrelated_event_ids: string[];
  global_observations: Record<string, number>;
}

export interface Sample {
  sample_id: string;
  category: string;
  category_zh: string;
  difficulty: string;
  difficulty_zh: string;
  template_id: string;
  split: string;
  title: string;
  event_count: number;
  window: SampleWindow;
  model_input: ModelInput;
}

export interface SampleFile {
  categories: Record<string, string>;
  samples: Sample[];
}

export interface InferStats {
  text: string;
  prompt_len: number;      // 模型概念上看到的全部 prompt token（system + user）
  prefill_len: number;     // 本次实际 prefill 的 token（KV 复用时为 user 增量）
  gen_seq_len: number;
  prefill_us: number;
  decode_us: number;
  ttfa_us: number;
  total_us: number;
  status: number;
  kv_active: boolean;
  kv_warmed: boolean;
  kv_system_tokens: number;
  kv_path: string;
  kv_fallback: string;
  kv_mode: number;
  infer_cpu_pct: number;
  infer_cpu_ticks: number;
  rss_before_kb: number;
  rss_peak_kb: number;
  mem_delta_kb: number;
  weight_rss_kb: number;
}

export interface KvInfo {
  enabled: boolean;
  active: boolean;
  warmed: boolean;
  systemTokens: number;
  fallback: string;
}

export interface InferResult {
  sampleId: string;
  raw: string;
  derived: Object | null;      // 模型原始 V5.1 派生式输出
  parsed: GoldLabel | null;    // 还原后的完整业务 JSON
  formatOk: boolean;
  retries: number;
  stats: InferStats;
  reason: string;
  normalizeCount: number;
  demoted: number;
}

export interface WorkerDoneMsg {
  type: string;
  raw: string;
  derivedJson: string;
  parsedJson: string;
  statsJson: string;
  retries: number;
  reason: string;
  normalizeCount: number;
  demoted: number;
  message: string;
  text: string;
}

export interface WorkerRunMsg {
  cmd: string;
  modelDir: string;
  reuseKv: boolean;
  messages: string;
  modelInputJson: string;
  maxTokens: number;
  repetitionPenalty: number;
}

export interface ChatMsg {
  role: string;
  content: string;
}