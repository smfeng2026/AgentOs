import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { EvidenceDocument } from '../capability/FloatingAttachments';

export const EVIDENCE_ACTION = 'wb.evidence:';

export interface WechatEvidenceContext {
  bridgeUrl: string;
  sessionId: string;
  decisionId: string;
  prompt: string;
  demoLive?: boolean;
  previewTemplate?: string;
}

interface WechatDraft {
  text: string;
  screenshots: string[];
  documents?: EvidenceDocument[];
}

interface EvidenceResult {
  ok: boolean;
  message: string;
}

export async function sendWechatEvidence(context: WechatEvidenceContext, draftJson: string): Promise<EvidenceResult> {
  if (draftJson.length > 8396800) {
    return { ok: false, message: '附件过大，请减少附件后重试' };
  }
  const request = http.createHttp();
  try {
    const draft = JSON.parse(draftJson) as WechatDraft;
    const documents = draft.documents ?? [];
    const path = documents.length > 0 ? '/evidence/files' : '/evidence';
    hilog.info(0x0001, 'WbEvidence', 'sending screenshots=%{public}d documents=%{public}d',
      draft.screenshots.length, documents.length);
    const response = await request.request(context.bridgeUrl + path, {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json', 'X-WB-Evidence': '1' },
      extraData: JSON.stringify({
        sessionId: context.sessionId,
        decisionId: context.decisionId,
        text: draft.text,
        screenshots: draft.screenshots,
        documents: documents
      }),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 5000,
      readTimeout: 95000
    });
    hilog.info(0x0001, 'WbEvidence', 'reply HTTP status=%{public}d', response.responseCode);
    if (response.responseCode === 404) {
      return { ok: false, message: documents.length > 0 ? '请在电脑重启新版 Bridge 后再发送文件' :
        '电脑 Bridge 未开启回传，请重新运行 ./agent/start-agent.sh' };
    }
    const result = JSON.parse(response.result as string) as EvidenceResult;
    return { ok: response.responseCode === 200 && result.ok === true,
      message: result.message || '电脑未确认接收' };
  } catch (err) {
    hilog.warn(0x0001, 'WbEvidence', 'reply transport failed code=%{public}d', (err as BusinessError).code ?? 0);
    return { ok: false, message: '未收到电脑回执，请检查 USB 连接后重试' };
  } finally {
    request.destroy();
  }
}
