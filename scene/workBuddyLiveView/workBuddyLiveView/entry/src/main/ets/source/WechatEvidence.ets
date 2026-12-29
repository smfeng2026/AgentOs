import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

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
}

interface EvidenceResult {
  ok: boolean;
  message: string;
}

export function isUsbBridge(url: string): boolean {
  return /^http:\/\/127\.0\.0\.1:[0-9]{1,5}$/.test(url);
}

export async function sendWechatEvidence(context: WechatEvidenceContext, draftJson: string): Promise<EvidenceResult> {
  if (!isUsbBridge(context.bridgeUrl)) {
    return { ok: false, message: '回复需要 USB 连接，请使用电脑 Bridge 打印的本机地址' };
  }
  if (draftJson.length > 2106000) {
    return { ok: false, message: '截图过大，请裁剪截图或减少张数后重试' };
  }
  const request = http.createHttp();
  try {
    const draft = JSON.parse(draftJson) as WechatDraft;
    hilog.info(0x0001, 'WbEvidence', 'sending screenshots=%{public}d draft chars=%{public}d',
      draft.screenshots.length, draftJson.length);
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
      readTimeout: 95000
    });
    hilog.info(0x0001, 'WbEvidence', 'reply HTTP status=%{public}d', response.responseCode);
    if (response.responseCode === 404) {
      return { ok: false, message: '电脑 Bridge 未开启回传。请停掉旧 Bridge，再运行 ./agent/start-agent.sh（USB）' };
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
