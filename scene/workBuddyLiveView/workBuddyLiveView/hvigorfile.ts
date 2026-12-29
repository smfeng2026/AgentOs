import { appTasks } from '@ohos/hvigor-ohos-plugin';
import { HvigorPlugin, HvigorNode, Task } from 'hvigor';
import * as path from 'path';
import * as fs from 'fs';
import { execFileSync } from 'child_process';
import { parseEnv } from 'util';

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

const cardModelConfigPlugin: HvigorPlugin = {
  pluginId: 'CardModelConfigPlugin',
  apply: () => {
    const project = process.cwd();
    const env = path.join(project, '.env');
    const settings = fs.existsSync(env) ? parseEnv(fs.readFileSync(env, 'utf8')) : {};
    const config = JSON.stringify({
      apiKey: (settings.WB_CARD_MODEL_API_KEY ?? '').trim(),
      model: (settings.WB_CARD_MODEL ?? '').trim() || 'volcengine/deepseek-v4.1-flash'
    });
    const output = path.join(project, 'entry/src/main/resources/rawfile/wb_card_model.json');
    if (!fs.existsSync(output) || fs.readFileSync(output, 'utf8') !== config) {
      fs.writeFileSync(output, config, { mode: 0o600 });
    }
  }
};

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
  plugins: [cardModelConfigPlugin, systemSignPlugin] /* Custom plugin to extend the functionality of Hvigor. */
}
