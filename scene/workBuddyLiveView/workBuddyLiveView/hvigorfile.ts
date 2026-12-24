import { appTasks } from '@ohos/hvigor-ohos-plugin';
import { HvigorPlugin, HvigorNode, Task } from 'hvigor';
import * as path from 'path';
import * as fs from 'fs';
import { execFileSync } from 'child_process';

/**
 * 构建完成后执行系统签名（见 hw_sign/sign.js）。
 * 签名结果覆盖 entry-default-signed.hap，因此安装的始终是系统签名的包。
 */
function runSystemSign(): void {
  // hvigor 在工程根目录（hvigorfile.ts 所在目录）下执行
  const signScript = path.join(process.cwd(), 'hw_sign', 'sign.js');
  if (!fs.existsSync(signScript)) {
    throw new Error(`未找到系统签名脚本：${signScript}`);
  }
  execFileSync(process.execPath, [signScript], { stdio: 'inherit' });
}

const systemSignPlugin: HvigorPlugin = {
  pluginId: 'SystemSignPlugin',
  apply: (node: HvigorNode) => {
    const entryNode = node.getSubNodeByName('entry');
    if (entryNode) {
      entryNode.afterNodeEvaluate((n: HvigorNode) => {
        const assembleHapTask = n.getTaskByName('assembleHap') as Task;
        if (assembleHapTask) {
          assembleHapTask.afterRun(() => {
            runSystemSign();
          });
        }
      });
    }
  }
};

export default {
  system: appTasks, /* Built-in plugin of Hvigor. It cannot be modified. */
  plugins: [systemSignPlugin] /* Custom plugin to extend the functionality of Hvigor. */
}
