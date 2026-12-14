# predictIntentApp — 端侧意图推理评测 App

基于 `model_store/derived/mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3`（MNN-Pocket-0.3B SFT v4.3 QAT 蒸馏 a3，MNN INT4，~175MB）的 HarmonyOS 评测应用。
**推理协议 = V5.1**（短键 JSON 输入 + 派生式 JSON 输出 + 短 system，见 `docs/优化版本纪要.md`）。
48 条人工批准测试样本（12 场景 × 4），端侧 MNN CPU 推理，输出意图预测 + 证据关联 + 速率指标。

## 功能与页面

| 页面 | 功能 |
|---|---|
| `pages/Index` | 场景筛选（12 类，点已选类别取消筛选）+ 样本列表（48 条，普通测试集在前）+ 模型预热状态灯 |
| `pages/Detail` | 样本完整输入：6h 窗口 + 30 条事件（时间/App/动作/内容 JSON）+「查看模型输入」「开始推理」 |
| `pages/ModelInput` | 实际发送给模型的 V5.1 内容：短 system + 短键 JSON（展开/紧凑、可复制） |
| `pages/Inference` | 流式生成 → 指标卡（输入/输出 tokens、Prefill/Decode tok/s、首 token 延迟、总耗时）→ 意图卡片（类别/目的/状态/置信度 + 直接证据/关联兴趣/反向证据事件 chips + 事实与未知项） |
| `pages/FullOutput` | 原始输出 / 协议派生 / 还原后结构化 三视图，支持复制 |

**模型生命周期**：应用启动（首页）即后台预热——首次复制 ~175MB 权重到沙箱 + 加载模型，首页显示状态；
推理页复用常驻 Worker，点推理即出首 token，「重新推理」不重复加载；退到后台/退出应用释放模型内存，回前台自动重新预热。

## V5.1 协议（端侧实现）

| 环节 | 实现 | 位置 |
|---|---|---|
| 输入压缩 | 业务 `model_input` → `{win, ev:[{id,t,app,act,c}]}`（app 去 `_app`、秒为 0 省略、跨天 `+Nd`、窗口头带日期锚点与时区；空 `history_intents` 不传） | `service/CompactProtocol.ets` `compressInput` |
| 输出还原 | 派生式 `{intents:[{..., rel:{s,r,c}, confirmed_facts:[{fact,src}]}]}` → 完整业务 JSON（补 `event_labels`/`unrelated_event_ids`/`global_observations`、id 列表、`source_event_ids`） | 同文件 `restoreOutput` |
| 归一（可审计） | rel 列表去重、同意图多关系取强（s > c > r）、杂交顶层 rel 忽略；计数在结果页展示 | 同上 + `RestoreStats` |
| 证据-action 降级（可审计） | restore 后把「动作不可能成为决定性证据」的 supporting 降级为 related_interest（104 个搜索/浏览/比较类动作，源自 V4.3 gold 统计），同步改写 event_labels；计数 `demoted` 落盘+展示。与服务器 `enforce_evidence_action_rules` 逐字对齐 | 同上 `enforceEvidenceActionRules` |
| 守卫 | JSON 提取/围栏剥离/尾逗号修复 → 结构不符即失败；失败样本定向重试一次 `repetition_penalty=1.1`（MNN greedy 默认跳过惩罚步，需 mixed+penalty 配置） | `service/JsonGuard.ets`、`napi_bridge.cpp` |
| 输出上限 | `max_new_tokens=800`（V5 gold max ~620 tok；提高上限不解决事实级循环，只会拉长 decode） | `service/InferenceService.ets` |
| **KV 复用**（默认关） | 常驻 system 块跨样本复用：`attention_mode=8`（float KV，保住 GQA decode 批处理）+ `reuse_kv`，样本间 `eraseHistory(sysLen,0)` 代替 `reset()`，只 prefill 用户增量；首条暖机全量。运行时三层自校验，不满足整条降级。详见 `../docs/端侧CPU内存基准报告.md` | `napi_bridge.cpp` `prepareKvLayout` |
| 双实现一致性 | `tests/protocol_vectors.json`（12 真实样本压缩/还原）+ `tests/repair_vectors.json`（13 条证据降级，含合成边界）Python 生成，Node 跑 ArkTS 转译版逐字比对 + 7 条守卫边界 | `scripts/gen_protocol_vectors.py`、`scripts/test_protocol_node.js` |

> **v5-a3 血缘同步（2026-12-08）**：训练版 system prompt（sha `19dcdc7c…`，含「证据判定清单」）已同步到
> `rawfile/system_prompt.txt`；服务器推理链在 restore 后追加证据-action 降级修复，端侧已同序移植。
> 换权重时若 prompt/转换器 sha 与产物 `protocol.json` 不符，必须先同步再部署，否则质量静默漂移。

```bash
# 协议一致性测试（改转换器/还原器后必跑）
node scripts/test_protocol_node.js      # 需 DevEco 自带 node
python3 scripts/gen_protocol_vectors.py # 重新生成向量（用 6h 的 venv 跑）
```

## 架构

```
ArkTS pages ── router ──> InferenceWorker (worker 线程)
                              │ import libpredictintent.so (NAPI)
                              ▼
                    napi_bridge.cpp ──> MNN Llm (libMNN.so, INT4 CPU)
                              │ 流式 token / 自测 TTFT+decode 计时
                              ▼
              CompactProtocol 还原 ──> JsonGuard 守卫/重试 ──> 结果页
```

- 权重打包在 rawfile（~175MB），首次推理复制到沙箱 `filesDir/model/`（带进度），之后跳过。
- system prompt = `prompts/sft_system_v5.txt` + taxonomy 契约（`sft_system_prompt_v5()` 产物，748 tok），落在 `rawfile/system_prompt.txt`；non-thinking 模式（NAPI 侧 `set_config`）。
- 样本来自 `6h_cross_app_intent/data/splits/{test,challenge_test}.jsonl`，由 `scripts/prepare_samples.py` 生成（固定种子 42，每类 4 条，普通测试集排前）。

## 权重文件（`llm.mnn.weight` 不入库）

`entry/src/main/resources/rawfile/model/llm.mnn.weight` **170,724,594 字节（约 170.7 MB）**，超过 GitHub 单文件 100 MB 限制，未随仓库提供。
clone 后必须先补齐该文件，否则首次预热会失败（`rawfile/model/` 内其余 4 个文件已随仓库提供）。

| 项 | 值 |
|---|---|
| 文件 | `llm.mnn.weight` |
| 大小 | 170,724,594 字节（约 162.8 MiB / 170.7 MB） |
| SHA256 | `f4141193fd367dd3dda109ebbe530810f8c1c4c12dbbc99e18a85bd5a98d201b` |
| 目标路径 | `entry/src/main/resources/rawfile/model/llm.mnn.weight` |

**方式一：魔塔下载（推荐）**

同一份文件发布在 `smfeng/mnn-pocket-0.3b-6h-intent-v5-a-mnn` 的 `int4/` 下，SHA256 与该仓库 `SHA256SUMS` 一致：

```bash
pip install modelscope
modelscope download --model smfeng/mnn-pocket-0.3b-6h-intent-v5-a-mnn int4/llm.mnn.weight \
  --local_dir /tmp/pocket-int4
cp /tmp/pocket-int4/int4/llm.mnn.weight entry/src/main/resources/rawfile/model/llm.mnn.weight
```

直连慢时可用 curl 走镜像/代理：`https://www.modelscope.cn/models/smfeng/mnn-pocket-0.3b-6h-intent-v5-a-mnn/resolve/master/int4/llm.mnn.weight`。

**方式二：本地已同步过 model_store 时直接复制**

`../model_store/derived/mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3/` 里的权重与上面同一份文件；注意**新 clone 该目录只有 manifest.json，没有权重**，需先下载。

```bash
cp ../model_store/derived/mnn-pocket-0.3b__v4.3__mnn-qat-int4__v5-a3/llm.mnn.weight \
   entry/src/main/resources/rawfile/model/llm.mnn.weight
```

**校验**

```bash
shasum -a 256 entry/src/main/resources/rawfile/model/llm.mnn.weight   # 应为 f4141193fd367dd3dda109ebbe530810f8c1c4c12dbbc99e18a85bd5a98d201b
```

## KV 复用（float KV / mode-8 · 默认暂关 · 详见 docs/prefixKV缓存评测报告.md）

> **结论：mode-8（float KV）+ reuse 机制成立、有真实收益，但默认暂关，待批量质量验证。**
> 同样本实测：第二次起 prefill 少算 787 tok，**首 token −33%（12.12→8.15s）**，decode 不被拖累（46.7≈OFF 45.3 tok/s）；
> 端到端 −27% 含输出长度运气，**净收益 ~20%**。首次暖机 ≈ OFF。
> 关键：传 `attention_mode=8`（float KV）而非 10——避免 MNN 强制 10→9（int8-K）关掉 GQA decode 批处理。
> 引擎有 run-to-run 非确定性（OFF 对 OFF 输出都不同），**逐字节一致不可作正确性判据**，需按六类质量指标批量验收。
> 详见 [`../docs/端侧CPU内存基准报告.md`](../docs/端侧CPU内存基准报告.md)。

实现：`reuse_kv=true` + `attention_mode=8`（MNN 在 `load()` 时固定 runtime hint，故切换需重载模型）。
样本间 `eraseHistory(sysLen, 0)` 丢掉 system 之后的 KV，只 prefill 用户增量；首样本仍全量 prefill（暖机）。

**三层安全网**（任一不满足即整条降级，输出不受影响，只损失速度）：
1. `apply_chat_template([system])` 去掉 assistant 标记后必须是完整 prompt 的**字符串前缀**；
2. 该前缀的 token 必须与完整 prompt 的 **token 级前缀**逐 token 相同；
3. `tokenize(sys) + tokenize(rest)` 必须等于 `tokenize(full)`。

离线 HF tokenizer 12/12 可拼接（system 753 tok）；端侧 MNN tokenizer 实测 system 787 tok。

**真机 A/B 步骤**（首页右上角 `KV复用 开/关` 胶囊，切换即重载模型）：
1. 选同一条样本 → 开始推理（首条全量）→ 再推理一次（增量）；
2. 切到另一档 → 再跑同一条样本；
3. 每次推理自动落盘 `filesDir/kv_ab_runs.jsonl`，`hdc file recv` 拉取后
   `python3 scripts/analyze_kv_ab.py results/kv_ab_runs.jsonl` 出对比表；
4. 正确性判据：开（第 2 次起）与关两档「结构化结果」JSON 必须**逐字节一致**；不一致即不应开启。

> **坑（已修）**：`.so` 的静态全局 `g_llm`/`g_kv` 活在进程里，`worker.terminate()` 不会卸载它们。
> 切换 KV 模式时新 worker 调 `init(dir, newMode)` 会命中旧实例；若模式不同必须 `Llm::destroy` 后按新
> 配置重载（attention hint 在 `load()` 时固定）。早期版本直接返回 false 导致「模型加载失败」。

## 构建

推荐用脚本（会自动注入本地签名配置，避免 `build-profile.json5` 被 git 还原后签名丢失）：

```bash
./scripts/build_hap.sh
```

签名材料存档在 `scripts/.local/signing.local.json`（**gitignore，含 DevEco 加密后的密码**，勿外传）。
新机器首次使用：在 DevEco 勾选自动签名后，把 `build-profile.json5` 的 `signingConfigs` 段存入该文件。

手动构建：

```bash
T=/Applications/DevEco-Studio.app/Contents/tools
export PATH=$T/node/bin:$PATH
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home   # PackageHap 需要 Java
export PATH=$JAVA_HOME/bin:$PATH
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export HVIGOR_USER_HOME=$PWD/.hvigor_home        # 避免写 ~/.hvigor
export npm_config_cache=$PWD/.npm_cache          # 避免 ~/.npm 权限问题
$T/ohpm/bin/ohpm install --all
$T/node/bin/node $T/hvigor/bin/hvigorw.js --mode module -p product=default assembleHap --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-signed.hap`（~175MB）。

**安装到真机需要签名**：用 DevEco Studio 打开本工程 → File > Project Structure > Signing Configs 勾选自动签名 → Run。

## MNN 运行时（已预编译）

- 源码快照：`.native_build/MNN`（来自服务器 MNN 3.6.2，gitignore）。
- 交叉编译：DevEco SDK 自带 cmake/ninja + ohos.toolchain.cmake，`OHOS_ARCH=arm64-v8a`、`MNN_BUILD_LLM=ON`、`MNN_SUPPORT_TRANSFORMER_FUSE=ON`、`MNN_ARM82=ON`、`MNN_SEP_BUILD=OFF`（llm 并入 libMNN.so）。
- 运行库在 `entry/libs/arm64-v8a/`：libMNN.so、libc++_shared.so；libpredictintent.so 由 hvigor 从 `entry/src/main/cpp` 编译。
- 重新编译 MNN 后需把新的 libMNN.so 复制回 `entry/libs/arm64-v8a/`。

## 注意

- 仅 arm64 真机（MNN CPU 后端）；模拟器 x86 不支持。
- 首次推理含 ~175MB 沙箱复制 + 模型加载，耗时计入「准备」阶段，不计入推理指标。
- 指标来自 NAPI 侧实测：首 token = `response()` 起点到第一次 token 回调；decode tok/s = `(总耗时−TTFT)` / `(gen_seq_len−1)`
  （MNN 纯文本路径不填 `LlmContext::ttfa_us`/`decode_us`，这两个字段只在 omni 路径赋值）。
- **未实现（待验证）**：prefix KV cache / `reuse_kv`（§3.2 提速项）。V5 下 system 从 2399→748 tok，
  prefill 占比从 ~50% 降到 ~30%，收益随之缩小；且 KV 复用写错会**静默污染证据归属**（最受关注的指标）。
  需按「同一样本开/关缓存逐字段比对」的真机 A/B 验证后再启用。接口已确认：`Llm::setPrefixCacheFile`
  需 `kvcache_mmap=true`，两调用写/读语义；`reuse_kv` 需 `attention_mode=10` + `eraseHistory(system_len, end)`。