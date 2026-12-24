/**
 * 系统签名：构建完成后，用 OpenHarmony 公开示例签名材料为 HAP 签名。
 *
 * 作用：让应用以系统应用身份运行。普通签名时系统不显示实况窗的服务按钮，系统签名后可以显示并点击。
 * 仅适用于本机调试，不能用于上架发布。
 *
 * 通常由 hvigorfile.ts 在 assembleHap 之后自动调用，也可以手动执行：
 *   node hw_sign/sign.js
 *
 * 依赖：
 *   - JDK：优先使用 JAVA_HOME 下的 java，其次是 DevEco Studio 自带的 JDK
 *   - 签名工具：优先使用 hw_sign/hap-sign-tool.jar，其次是 DevEco SDK 自带的（需要环境变量 DEVECO_SDK_HOME）
 */
const path = require('path');
const fs = require('fs');
const { execSync } = require('child_process');

const projectRoot = path.resolve(__dirname, '..');
const signDir = __dirname;
const buildOutputDir = path.join(projectRoot, 'entry', 'build', 'default', 'outputs', 'default');
const PROFILE_FILE = path.join(signDir, 'profile.p7b');

/** 读取 JSON5 配置（去掉注释和尾随逗号后按 JSON 解析） */
function loadConfig() {
  const raw = fs.readFileSync(path.join(signDir, 'sign-config.json5'), 'utf-8');
  const json = raw
    .replace(/\/\/.*$/gm, '')
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/,\s*}/g, '}')
    .replace(/,\s*]/g, ']');
  return JSON.parse(json);
}

/** 定位 java 可执行文件 */
function findJava() {
  const candidates = [];
  if (process.env.JAVA_HOME) {
    candidates.push(path.join(process.env.JAVA_HOME, 'bin', 'java'));
  }
  candidates.push('/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home/bin/java');
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) {
      return candidate;
    }
  }
  return 'java';
}

/** 定位签名工具 jar */
function findSignTool() {
  const local = path.join(signDir, 'hap-sign-tool.jar');
  if (fs.existsSync(local)) {
    return local;
  }
  if (process.env.DEVECO_SDK_HOME) {
    const inSdk = path.join(process.env.DEVECO_SDK_HOME, 'default', 'openharmony', 'toolchains', 'lib', 'hap-sign-tool.jar');
    if (fs.existsSync(inSdk)) {
      return inSdk;
    }
  }
  throw new Error('找不到 hap-sign-tool.jar：请设置环境变量 DEVECO_SDK_HOME，或把该文件放到 hw_sign/ 目录');
}

/** 用 Profile 签名证书给模板签名，生成 p7b（模板比已有 p7b 新时重新生成） */
function generateProfile(config, java, signTool) {
  const template = path.join(signDir, config.profileTemplate);
  const profileCert = path.join(signDir, config.profileCertFile);
  const outdated = !fs.existsSync(PROFILE_FILE)
    || fs.statSync(template).mtimeMs > fs.statSync(PROFILE_FILE).mtimeMs
    || fs.statSync(profileCert).mtimeMs > fs.statSync(PROFILE_FILE).mtimeMs;
  if (!outdated) {
    console.log('[hw_sign] Profile 已是最新，跳过生成');
    return;
  }
  execSync([
    `"${java}" -jar "${signTool}" sign-profile`,
    '-mode localSign',
    `-keyAlias "${config.profileKeyAlias}"`,
    `-keyPwd "${config.keyPwd}"`,
    `-keystorePwd "${config.keystorePwd}"`,
    `-keystoreFile "${path.join(signDir, config.keystoreFile)}"`,
    `-profileCertFile "${profileCert}"`,
    `-inFile "${template}"`,
    `-outFile "${PROFILE_FILE}"`,
    `-signAlg "${config.signAlg}"`,
  ].join(' '), { stdio: 'inherit' });
  console.log('[hw_sign] Profile 生成成功');
}

/** 用应用证书和 Profile 给未签名的 HAP 签名，输出覆盖 entry-default-signed.hap */
function signHap(config, java, signTool) {
  const inputFile = path.join(buildOutputDir, 'entry-default-unsigned.hap');
  const outputFile = path.join(buildOutputDir, 'entry-default-signed.hap');
  if (!fs.existsSync(inputFile)) {
    throw new Error(`未找到未签名的 HAP：${inputFile}`);
  }
  execSync([
    `"${java}" -jar "${signTool}" sign-app`,
    '-mode localSign',
    `-keyAlias "${config.keyAlias}"`,
    `-keyPwd "${config.keyPwd}"`,
    `-keystorePwd "${config.keystorePwd}"`,
    `-keystoreFile "${path.join(signDir, config.keystoreFile)}"`,
    `-appCertFile "${path.join(signDir, config.appCertFile)}"`,
    `-profileFile "${PROFILE_FILE}"`,
    `-inFile "${inputFile}"`,
    `-outFile "${outputFile}"`,
    `-signAlg "${config.signAlg}"`,
  ].join(' '), { stdio: 'inherit' });
  console.log(`[hw_sign] 系统签名完成：${outputFile}`);
}

function main() {
  const config = loadConfig();
  const java = findJava();
  const signTool = findSignTool();
  generateProfile(config, java, signTool);
  signHap(config, java, signTool);
}

try {
  main();
} catch (error) {
  console.error('[hw_sign] 系统签名失败：', error.message);
  process.exit(1);
}
