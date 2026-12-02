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
  prompt_len: number;
  gen_seq_len: number;
  prefill_us: number;
  decode_us: number;
  ttfa_us: number;
  total_us: number;
  status: number;
}

export interface InferResult {
  sampleId: string;
  raw: string;
  parsed: GoldLabel | null;
  formatOk: boolean;
  retries: number;
  stats: InferStats;
}

export interface WorkerDoneMsg {
  type: string;
  raw: string;
  parsedJson: string;
  statsJson: string;
  retries: number;
  message: string;
  text: string;
}

export interface WorkerRunMsg {
  cmd: string;
  modelDir: string;
  messages: string;
  maxTokens: number;
}

export interface ChatMsg {
  role: string;
  content: string;
}