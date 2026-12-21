import { LiveViewLockScreenExtensionAbility } from '@kit.LiveViewKit';
import { UIExtensionContentSession, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * 锁屏沉浸实况窗扩展：独立子进程实时渲染自绘决策页（非快照）。
 * onSessionCreate 收到 liveViewLockScreenAbilityParameters（prompt/risk/optionsJson），
 * 经 loadContent 的 LocalStorage 传给页面（此通道绑定可靠，@LocalStorageProp 可读）。
 */
export default class WbLockScreenExtension extends LiveViewLockScreenExtensionAbility {
  onSessionCreate(want: Want, session: UIExtensionContentSession): void {
    const params: Record<string, Object> = (want.parameters ?? {}) as Record<string, Object>;
    const storage = new LocalStorage();
    storage.setOrCreate('prompt', String(params['prompt'] ?? '需要你的决定'));
    storage.setOrCreate('risk', String(params['risk'] ?? '中'));
    storage.setOrCreate('optionsJson', String(params['optionsJson'] ?? '[]'));
    hilog.info(0x0001, 'WbLockScreen', 'onSessionCreate prompt=%{public}s', String(params['prompt'] ?? ''));
    session.loadContent('pages/LvLockScreenCard', storage);
  }

  onSessionDestroy(session: UIExtensionContentSession): void {
    hilog.info(0x0001, 'WbLockScreen', 'onSessionDestroy');
  }
}