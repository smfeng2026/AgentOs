import { DecisionOption } from '../../model/TaskState';

/** 实况窗模板类型：进度 / 决策 / 补充资料 / 已结束 */
export const KIND_PROGRESS = 'progress';
export const KIND_DECISION = 'decision';
export const KIND_EVIDENCE = 'evidence';
export const KIND_DONE = 'done';

/**
 * 下发给渲染层的实况窗模板。字段与 wechat_chat.html 的 syncLiveTemplate 约定一致，
 * 由 TemplateMapper 从任务状态生成，渲染层只按 kind 与呈现态绘制。
 */
export interface LiveTemplate {
  kind: string;
  title: string;
  headline: string;
  detail: string;
  status: string;
  done: number;
  total: number;
  options: DecisionOption[];
  voice: boolean;
  running: boolean;
  decisionId: string;
  progressKey?: string;
}
