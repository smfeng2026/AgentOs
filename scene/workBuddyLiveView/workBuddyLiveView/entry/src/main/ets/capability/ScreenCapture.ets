import { screenshot } from '@kit.ArkUI';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';

/**
 * 申请全屏截图权限。该权限为 normal 级用户授权，不需要 ACL。
 * @returns 是否已获授权
 */
export async function ensureScreenCapturePermission(context: common.UIAbilityContext): Promise<boolean> {
  const auth = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(context,
    ['ohos.permission.CUSTOM_SCREEN_CAPTURE']);
  return auth.authResults[0] === 0;
}

/**
 * 截取当前整屏。选区截图（screenshot.pick）在部分机型返回 801 不支持，故统一用全屏截图。
 * 调用方需先收起悬浮窗，避免把实况窗卡片本身拍进截图。
 */
export function captureFullScreen(): Promise<image.PixelMap> {
  return screenshot.capture();
}
