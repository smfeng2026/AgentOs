import { http } from '@kit.NetworkKit';

export const EVIDENCE_ACTION = 'wb.evidence:';

export interface WechatEvidenceContext {
  bridgeUrl: string;
  sessionId: string;
  decisionId: string;
  prompt: string;
  demoLive?: boolean;
}

interface WechatDraft {
  text: string;
  screenshots: string[];
}

interface EvidenceResult {
  ok: boolean;
  message: string;
}

export function isUsbBridge(url: string): boolean {
  return /^http:\/\/127\.0\.0\.1:[0-9]{1,5}$/.test(url);
}

export async function sendWechatEvidence(context: WechatEvidenceContext, draftJson: string): Promise<EvidenceResult> {
  if (!isUsbBridge(context.bridgeUrl) || draftJson.length > 2106000) {
    return { ok: false, message: '请连接 USB 专用 Bridge，并检查截图大小' };
  }
  const request = http.createHttp();
  try {
    const draft = JSON.parse(draftJson) as WechatDraft;
    const response = await request.request(context.bridgeUrl + '/evidence', {
      method: http.RequestMethod.POST,
      header: { 'Content-Type': 'application/json', 'X-WB-Evidence': '1' },
      extraData: JSON.stringify({
        sessionId: context.sessionId,
        decisionId: context.decisionId,
        text: draft.text,
        screenshots: draft.screenshots
      }),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 5000,
      readTimeout: 22000
    });
    const result = JSON.parse(response.result as string) as EvidenceResult;
    return { ok: response.responseCode === 200 && result.ok === true,
      message: result.message || '电脑未确认接收' };
  } catch (_) {
    return { ok: false, message: '未收到电脑回执，请检查 USB 连接后重试' };
  } finally {
    request.destroy();
  }
}
