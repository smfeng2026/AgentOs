import { router, window } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';

/** 供 HTML 页内返回箭头调用的桥 */
class WbBridge {
  exit(): void {
    router.back();
  }
}

/**
 * 全屏微信场景页：用 Web 组件渲染 rawfile/wechat_chat.html（SVG 图标与 UX 稿同源），
 * 铺满整屏（隐藏系统状态栏与底部导航条，HTML 自绘状态栏）。返回退出并恢复系统栏。
 */
@Entry
@Component
struct WechatScene {
  private win: window.Window | undefined = undefined;
  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: WbBridge = new WbBridge();

  aboutToAppear(): void {
    window.getLastWindow(this.getUIContext().getHostContext()).then((w: window.Window) => {
      this.win = w;
      w.setWindowLayoutFullScreen(true);
      w.setSpecificSystemBarEnabled('status', false);
      w.setSpecificSystemBarEnabled('navigationIndicator', false);
    }).catch(() => {
      // 设置失败时仍按普通页面展示
    });
  }

  aboutToDisappear(): void {
    const w = this.win;
    if (w) {
      w.setSpecificSystemBarEnabled('status', true);
      w.setSpecificSystemBarEnabled('navigationIndicator', true);
      w.setWindowLayoutFullScreen(false);
    }
  }

  onBackPress(): boolean {
    router.back();
    return true;
  }

  build() {
    Column() {
      Web({ src: $rawfile('wechat_chat.html'), controller: this.controller })
        .javaScriptProxy({
          object: this.bridge,
          name: 'wbBridge',
          methodList: ['exit'],
          controller: this.controller,
        })
        .width('100%')
        .height('100%')
    }
    .width('100%')
    .height('100%')
  }
}
