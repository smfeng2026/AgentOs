import { common } from '@kit.AbilityKit';
import { display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG = 'WbFloatingLive';
const CARD_WIDTH = 370;

export class FloatingLiveWindow {
  private overlay?: window.Window;
  private operations: Promise<void> = Promise.resolve();
  private visible: boolean = false;
  private capturing: boolean = false;
  private requested: string = 'collapsed';
  private lastLayout: string = '';
  private bottomInset: number = 0;
  private topInset: number = 0;

  prepare(context: common.UIAbilityContext): Promise<void> {
    return this.enqueue(async () => {
      if (this.overlay) return;
      const main = await window.getLastWindow(context);
      this.topInset = main.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height;
      this.bottomInset = main.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
      const overlay = await window.createWindow({
        name: 'WorkBuddyFloatingLive',
        windowType: window.WindowType.TYPE_FLOAT,
        ctx: context
      });
      try {
        await overlay.loadContent('pages/FloatingLiveScene');
        overlay.setWindowBackgroundColor('#00000000');
        this.overlay = overlay;
        await this.layout();
        hilog.info(0x0001, TAG, 'global floating window ready');
      } catch (err) {
        this.overlay = undefined;
        await overlay.destroyWindow();
        throw err as Error;
      }
    });
  }

  refresh(): Promise<void> {
    return this.enqueue(() => this.layout());
  }

  setVisible(visible: boolean): Promise<void> {
    this.visible = visible;
    return this.refresh();
  }

  setPresentation(presentation: string): Promise<void> {
    this.requested = presentation;
    return this.refresh();
  }

  restoreMainWindow(): Promise<void> {
    return this.enqueue(async () => {
      await this.overlay?.restoreMainWindow();
    });
  }

  setCapturing(capturing: boolean): Promise<void> {
    this.capturing = capturing;
    return this.refresh();
  }

  close(): Promise<void> {
    this.visible = false;
    return this.enqueue(async () => {
      const old = this.overlay;
      this.overlay = undefined;
      this.lastLayout = '';
      this.requested = 'collapsed';
      this.capturing = false;
      if (old) await old.destroyWindow();
    });
  }

  private enqueue(run: () => Promise<void>): Promise<void> {
    const result = this.operations.then(run);
    this.operations = result.catch((err: BusinessError) => {
      hilog.warn(0x0001, TAG, 'window operation failed code=%{public}d', err.code ?? 0);
    });
    return result;
  }

  private async layout(): Promise<void> {
    const overlay = this.overlay;
    if (!overlay) return;
    if (!this.visible || this.capturing) {
      if (overlay.isWindowShowing()) await overlay.minimize();
      return;
    }
    const screen = display.getDefaultDisplaySync();
    const ratio = screen.densityPixels;
    const scale = Math.min(1, (screen.width / ratio - 24) / CARD_WIDTH);
    const compact = this.requested === 'collapsed';
    const panel = this.requested === 'panel';
    const width = Math.round((compact ? 188 : CARD_WIDTH) * scale * ratio);
    const top = Math.max(this.topInset, Math.round(32 * ratio)) + Math.round(6 * ratio);
    const desiredHeight = Math.round((compact ? 41 : panel ? 450 : 207) * scale * ratio);
    const height = Math.min(desiredHeight, screen.height - top - this.bottomInset);
    const x = Math.round((screen.width - width) / 2);
    const canFocus = !compact;
    const signature = [x, top, width, height, Number(canFocus)].join(':');
    if (signature !== this.lastLayout) {
      await overlay.resize(width, height);
      await overlay.moveWindowTo(x, top);
      await overlay.setWindowFocusable(canFocus);
      this.lastLayout = signature;
    }
    if (!overlay.isWindowShowing()) {
      await overlay.showWindow();
      hilog.info(0x0001, TAG, 'floating window shown');
    }
  }
}

export const floatingLiveWindow = new FloatingLiveWindow();
