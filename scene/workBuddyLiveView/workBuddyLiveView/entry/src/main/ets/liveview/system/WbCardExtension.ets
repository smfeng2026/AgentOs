import { LiveViewCardExtensionAbility, CardInfo } from '@kit.LiveViewKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * 实况窗卡片自定义扩展区：onRender 返回 CardInfo，由系统在扩展区渲染 LvDecisionCard 页面。
 * 决策数据通过 CustomLayout.abilityParameters 传入（prompt/risk/optionsJson）。
 * 约束：独立子进程、不能网络、不能跨进程拉起 Ability、单次运行 < 80ms，故这里只做轻量数据搬运。
 */
export default class WbCardExtension extends LiveViewCardExtensionAbility {
  onRender(param: Record<string, string>): CardInfo {
    hilog.info(0x0001, 'WbCardExtension', 'onRender called keys=%{public}s prompt=%{public}s',
      Object.keys(param).join(','), param['prompt'] ?? 'none');
    const storage = new LocalStorage();
    const prompt = param['prompt'];
    const risk = param['risk'];
    const optionsJson = param['optionsJson'];
    const colorMode = param['ohos.extra.param.key.colorMode'];
    storage.setOrCreate('prompt', prompt ? prompt : '需要你的决定');
    storage.setOrCreate('risk', risk ? risk : '中');
    storage.setOrCreate('optionsJson', optionsJson ? optionsJson : '[]');
    storage.setOrCreate('colorMode', colorMode ? colorMode : 'light');
    hilog.info(0x0001, 'WbCardExtension', 'storage check prompt=%{public}s options=%{public}s',
      String(storage.get('prompt')), String(storage.get('optionsJson')));
    const info: CardInfo = {
      pagePath: 'pages/LvDecisionCard',
      storage: storage,
    };
    return info;
  }
}