# **MNN-Pocket-0.3B 论分析报告**

原文核验版

技术报告

arXiv:2611.12311v2

**论文名称：** MNN-Pocket-0.3B Technical Report

**作者团队：** 阿里巴巴淘天集团 MNN Team

**研究方向：** 小语言模型（SLM）、端侧大模型、模型蒸馏、量化训练、移动端推理。

**论文原文：** [arXiv HTML](https://arxiv.org/html/2611.12311?utm_source=chatgpt.com) | [PDF](https://arxiv.org/pdf/2611.12311?utm_source=chatgpt.com)

这次我以论文原文为依据重新梳理，重点区分作者实际实现的技术、实验验证的结论，以及论文中尚未充分证明的部分。

分析链接：https://chatgpt.com/s/t_6b04210eda5c8191b870eefe21df6fa5
模型权重：https://huggingface.co/taobao-mnn/MNN-Pocket-0.3B-MNN/tree/main

## **一、论文核心结论**

### **1. 这篇论文究竟研究什么？**

论文研究的是一个核心问题：

**如何在只有约 300M 参数的情况下，构建一个兼顾模型能力、推理速度、内存占用和移动端部署效率的通用语言模型？**

这与传统大模型研究有明显区别。

传统大模型往往优先考虑模型能力，通过增加参数、训练数据和计算资源提升性能。

而端侧模型必须同时面对：

- 参数规模有限。
- 设备内存有限。
- CPU、GPU、NPU 硬件差异。
- 推理延迟要求较高。
- 长上下文带来的 KV Cache 开销。
- 模型能力不能因为量化而明显下降。

作者提出的不是一个孤立的模型压缩算法，而是一套完整的协同优化方案：

## **MNN-Pocket 技术体系**

**Architecture**

模型架构与 Tokenizer 协同设计

**Pre-training**

多维数据工程与分阶段预训练

**Post-training**

SFT、MOPD、QAT

**Inference**

MNN 推理引擎与硬件优化

**最终目标：高能力、低内存、低延迟的端侧语言模型**

### **2. 论文最重要的技术指标**

| 指标             | 论文报告                           |
| -------------- | ------------------------------ |
| 参数规模           | 约 300M                         |
| 模型架构           | Dense Decoder-only Transformer |
| Transformer 层数 | 28                             |
| Tokenizer 词表   | 64K                            |
| 最大上下文          | 32K                            |
| 预训练数据          | 约 4.1T Tokens                  |
| INT4 权重体积      | 173MB                          |
| M5 Prefill     | 8,721 Tokens/s                 |
| M5 Decode      | 466 Tokens/s                   |

这里需要区分两个概念：

- 173MB 是 INT4 模型权重部署体积。
- 设备实际运行时的峰值内存还需要包括 KV Cache、激活值、运行时缓冲区等，不能把 173MB 理解为整个应用的内存占用。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **二、技术创新一：面向端侧硬件的模型架构与 Tokenizer 协同设计**

这是论文的第一项核心创新。

### **1. 为什么选择 Dense Transformer？**

作者没有采用 MoE，而是选择 Dense Decoder-only Transformer。

原因在于端侧推理与云端推理的硬件条件不同。

MoE 可以增加模型总参数量，同时控制激活参数量，但会引入：

- 专家路由开销。
- 非连续内存访问。
- 更大的总参数存储需求。
- Batch=1 场景下的访存效率问题。

对于手机这样的设备，模型推理往往是单请求、低 Batch 的自回归生成，因此参数访问的连续性和内存带宽非常重要。

作者从 Qwen3 Dense 架构缩放得到基础模型。

### **2. 如何确定 300M 参数规模？**

作者采用两阶段搜索。

[Zihao-Eric GUO's homepage](https://images.openai.com/static-rsc-4/fSa03IqXggP5GdtF6qAJXN7BYymbQgnGjrI9PEzwg6yi3odUoI0UBMHHUu1jQSiOtA_k4rXDh3Xb9QjBZy0fBOhO394fh_5Q2aFYAjZxtnbdAOoXlJUfUIrjm2VsdtuWc2QO1Oxj9XSWK32l-h-wIlFhsJ9O9A1_E9LE7QEJRGM?purpose=inline)

[zihao-guo.github.io](https://zihao-guo.github.io/pages/project.html?utm_source=chatgpt.com)

第一阶段：搜索模型规模。

在 M5 iPad Pro + MNN Metal 环境下，测试约 50M～1.3B 参数的模型。

设置两个约束：

- 峰值内存不超过 300MB。
- Decode 速度达到 200 Tokens/s。

在 W4A16 量化、输入输出长度各 256 Token 的测试条件下，约 300M 参数是满足两个约束的最大候选规模。

第二阶段：搜索网络内部结构。

作者在约 300M 参数预算下比较不同层数：

| 层数   | 研究结论                  |
| ---- | --------------------- |
| 16 层 | 模型训练损失和评测表现较差         |
| 28 层 | 能力和推理效率的综合平衡更好        |
| 36 层 | 没有进一步提升评测能力，Decode 下降 |

36 层模型的 Decode 速度从 355 降至 323 Tokens/s，而 28 层模型取得相同的评测平均分。

因此选择 28 层。

**关键认识：** 小模型并不是简单缩小大模型即可，层数、宽度、Attention、FFN 和硬件执行效率之间需要重新平衡。

### **3. Tokenizer 裁剪：从 151K 到 64K**

这是论文中一个很值得研究的细节。

传统 Tokenizer 词表越大，通常意味着文本压缩能力越强，但词表参数也会增加。

对于小模型，Embedding 和 LM Head 占据的参数比例尤其值得关注。

作者从 Qwen3 原始 Tokenizer 出发：

1. 构建约 6GiB 的中英文、数学、代码和指令数据。
2. 使用原始 Tokenizer 对数据进行编码。
3. 统计 Token 出现频率。
4. 在 64K 词表预算下优先保留高频 Token。
5. 保留特殊 Token。
6. 保留 256 个 Byte-fallback Token。
7. 保留所选 Token 对应的完整 BPE Merge 依赖链。
8. 将 Token ID 重新映射为连续编号。

[Understanding Byte Pair Encoding (BPE) | by Kumar Harsh | Mar, 2026 | Medium](https://images.openai.com/static-rsc-4/RUAeJf6X5e_Y4J8Yw9eDw1Fgi5HMoE2KDnptDSv1meHDe6hJ4-7u73dMcPsFrdYsxXiCpw5gyYuacLXJhpWvQXVwuzHDzY8ZVedQChwOnrMILY1gkGqnOtBIAh7usU4dbKRvz-bEMP1BPIRr8OzaTbALF2u2ttD442LYBelmL74?purpose=inline)

[medium.com](https://medium.com/%40kumarharshrivastava/understanding-byte-pair-encoding-bpe-c4d998208e66?utm_source=chatgpt.com)

其中最关键的是 Dependency-aware Vocabulary Pruning。

它不仅是简单删除低频 Token，而是考虑 BPE Merge 的依赖关系，尽量避免破坏原有分词机制。

最终词表从约 151K 降到 64K，减少约 57%。

**技术价值：**

- 减少 Embedding 参数。
- 减少 LM Head 参数。
- 降低输出投影计算量。
- 减少模型权重体积。
- 降低词表相关的 Decode 开销。

但论文仍需要进一步提供不同语言、代码和数学场景的平均 Token 数对比，才能更充分地证明裁剪后 Tokenizer 的综合效率。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **三、技术创新二：多维度数据工程与四阶段预训练**

这是论文最重要的基础能力构建方案。

作者认为，300M 参数模型的容量有限，不能简单照搬大模型的预训练策略。训练数据的质量、知识密度、难度以及领域比例都会明显影响最终性能。

### **1. 五维训练数据体系**

作者为训练数据设计了五个维度：

| 维度                | 含义   | 具体作用              |
| ----------------- | ---- | ----------------- |
| Domain            | 领域   | 区分中英文、数学、代码等      |
| Quality           | 质量   | 衡量数据清洁度、连贯性和学习价值  |
| Knowledge Density | 知识密度 | 衡量实体、概念及有效信息的密集程度 |
| Difficulty        | 难度   | 衡量知识前置要求和推理复杂度    |
| Style             | 风格   | 区分文本、问答、列表、表格等    |

每个维度不是简单的二分类，而是形成细粒度的数据分桶。

例如：

- 数学领域中的高质量、高知识密度、高难度数据。
- 代码领域中的高质量、中等知识密度、中等难度数据。
- 中文领域中的高质量问答数据。

其数据桶可以表示为：

\\[ b=(m,q,d,h,s) \\]

其中分别对应领域、质量、知识密度、难度和数据风格。

这里有一个重要区别：

传统数据工程通常关注数据是否合格，而作者进一步关注数据在什么训练阶段使用，以及应该占据多大比例。

### **2. 数据处理方法**

论文描述了以下处理过程：

1. 数据清洗与去重。
2. 对问答、表格、列表等半结构化数据进行结构化改写和规范化。
3. 使用前沿模型对部分数学和代码样本进行知识补充。
4. 增加相关概念、中间推理过程和解释性注释。
5. 对数据进行五维标签标注。
6. 形成可按训练阶段动态采样的数据桶。

其核心思想是提升有效知识密度和数据可学习性，而不是单纯增加训练语料。

### **3. 训练配比搜索：Proxy Training + Model Update Interpolation**

这是一个比较有研究价值的训练配方优化方法。

作者不是直接尝试所有数据配比，而是先通过短周期训练进行代理实验。

具体流程：

**共同初始模型**

**配比方案 A**

短周期 Proxy Training

**配比方案 B**

短周期 Proxy Training

**配比方案 C**

短周期 Proxy Training

**模型参数更新插值**

\\(\widetilde{\theta}=\theta_0+\sum_i\alpha_i\Delta\theta_i\\)

**筛选优质候选数据配比**

**真实混合数据训练与验证**

这里的模型更新插值：

\\[ \widetilde{\theta} = \theta_0+\sum_i\alpha_i\Delta\theta_i \\]

其中：

- \\(\theta_0\\)：共同初始模型参数。
- \\(\Delta\theta_i\\)：不同数据配比训练产生的参数更新。
- \\(\alpha_i\\)：组合权重。

要特别注意：作者没有把参数插值结果直接作为最终模型，而是将其用于初步筛选。最终仍然需要使用真实混合数据进行训练和验证。

验证指标包括：

- 收敛情况。
- 验证集 Loss。
- 下游任务能力。
- 不同领域之间的能力退化。

### **4. 四阶段预训练配置**

根据论文 Table 1 整理。

| 阶段             | 训练 Token | Context Length | 学习率  |
| -------------- | -------- | -------------- | ---- |
| Stable Stage 1 | 3T       | 4K             | 3e-4 |
| Stable Stage 2 | 800B     | 4K             | 1e-4 |
| Short Decay    | 200B     | 4K             | 4e-5 |
| Long Decay     | 100B     | 32K            | 4e-5 |
| **总计**         | **4.1T** | —              | —    |

其他重要配置：

- Optimizer：AdamW。
- Batch Size：前两个阶段及 Short Decay 为 1024，Long Decay 为 128。
- 每步 Token 数：约 4.2M。
- Weight Decay：0.1。
- Gradient Clipping：1.0。
- 训练硬件：32 张 GPU。

训练时间：

| 阶段             | 时间    |
| -------------- | ----- |
| Stable Stage 1 | 7～8 周 |
| Stable Stage 2 | 约 2 周 |
| Short Decay    | 2～3 天 |
| Long Decay     | 2～3 天 |

[Tips for LLM Pretraining and Evaluating Reward Models](https://images.openai.com/static-rsc-4/hKMDIyWU1ag1SoRTit0_Bj_9RtdDDb2D_0-Dn-0XV6P4F_dqOnQNQtcsRFfQzYdPrFC_UUx2J4q_n4unOhIfuXwGDSKiueLKQG92hvhpeV3w9JwqZIDF6UPO_qPedItoyDUQ2wQnH9EPXKijFaWJN8IuRMHNO9kuyLxk8DXV28g?purpose=inline)

[magazine.sebastianraschka.com](https://magazine.sebastianraschka.com/p/tips-for-llm-pretraining-and-evaluating-rms?utm_source=chatgpt.com)

**我的技术解读：**

这四个阶段并不是简单的学习率逐渐下降，而是数据组成、优化策略和上下文长度协同调整。

其中 Long Decay 将上下文长度提高到 32K，主要解决长上下文适配问题。

但需要注意，32K 是模型支持的上下文长度，不代表论文已经证明模型在 32K 长文本下具备很强的信息检索和复杂推理能力。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv+1

## **四、技术创新三：SFT Loop Engine——基于 Agent 的迭代式数据优化**

### **1. 研究动机**

预训练主要解决基础语言能力和知识学习问题，但模型经过预训练后仍然可能存在：

- 数学题解答不正确。
- 代码生成存在逻辑错误。
- 指令遵循能力不足。
- 某些知识领域表现较差。
- 输出格式不稳定。

传统 SFT 的优化过程通常依赖人工分析失败案例，再制作新训练数据。

作者希望将这个过程变成自动化流程。

### **2. SFT 数据体系**

论文最终使用的 SFT 数据包括：

# **3.16M**

**训练样本**

# **1.83B**

Assistant Tokens

# **116.6K**

定向合成样本

# **1,511**

细粒度类别

# **154**

中层类别

按照能力维度的数据配比：

SFT 数据按照能力类别划分，比例依据论文 Table 2。

Code

Creative Writing

Instruction Following

Knowledge QA

Mathematics

Others

可以看出，代码、知识问答和数学占据主要比例，Instruction Following 单独统计的比例仅为 1.29%。

### **3. SFT Loop Engine 的工作机制**

作者构建了一个由 Main Agent 和三个 Subagent 协作的数据迭代体系。

**Main Agent**

工作流状态管理与模型版本决策

**Train & Evaluate**

训练模型与收集评测结果

**Refine Data**

数据分析和定向合成

**Subagent A：失败归因**

将错误回答及生成轨迹映射到细粒度任务类别。

**Subagent B：数据配额**

根据历史数据统计和失败分布确定各类别、各语言的合成配额。

**Subagent C：数据生成与审核**

合成新样本，执行去重和数据泄漏筛查。

**更新 SFT 数据集，进入下一轮训练**

整个流程可以概括为：

\\[ \text{Train} \rightarrow \text{Evaluate} \rightarrow \text{Diagnose} \rightarrow \text{Synthesize} \rightarrow \text{Retrain} \\]

其中一个重要的防泄漏设计是：数据生成 Agent 不接触原始评测样本，只依据错误类别和统计信息生成训练数据。

### **4. 这一技术的实际创新程度**

我认为它的主要价值在于工程体系，而不是提出了一种全新的机器学习算法。

其主要贡献是：

- 将错误分析结构化。
- 将失败类型映射到训练数据分类体系。
- 根据错误分布动态分配合成数据配额。
- 将数据生成和质量审核纳入自动工作流。
- 支持多轮 SFT 迭代。

**需要谨慎理解 Recursive Self-Improvement（RSI）。**

论文使用了递归自改进这一表述，但实际实现是离线训练、评估和数据合成闭环。它不意味着模型在普通用户使用过程中能够自主更新参数，也不意味着模型已经具备完全自主的自我进化能力。

此外，论文没有提供足够详细的多轮迭代消融实验来独立量化 SFT Loop Engine 本身的贡献。因此不能将最终模型的全部能力提升都归因于它。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **五、技术创新四：MOPD——多教师 On-Policy 知识蒸馏**

这是论文中最值得深入研究的训练算法。

### **1. 为什么提出 MOPD？**

一个 300M 参数模型很难在有限容量下同时具备很强的数学、代码、知识和指令遵循能力。

作者考虑到两个问题：

**问题一：多领域强化学习存在目标冲突。**

数学、代码和知识领域的优化目标并不完全相同。将它们放在同一个强化学习训练过程中，可能出现梯度冲突。

**问题二：顺序训练可能产生领域遗忘。**

如果先强化数学，再强化代码，后续训练可能损害之前获得的数学能力。

作者提出 MOPD，将不同领域的专家模型分别训练，然后将能力整合到统一学生模型中。

### **2. 教师模型设计**

论文构建了四个领域专家：

| Teacher             | 优化领域 |
| ------------------- | ---- |
| Code Teacher        | 代码生成 |
| Math Teacher        | 数学推理 |
| Knowledge Teacher   | 知识问答 |
| Instruction Teacher | 指令遵循 |

四个教师：

- 从共同基础模型初始化。
- 使用不同领域的 RL 目标进行训练。
- 保持相同架构。
- 保持相同 Tokenizer 和词表。
- 使用相同 Chat Template。

训练样本带有领域标签，系统根据标签确定对应教师。

这意味着教师选择是基于数据领域标签的确定性路由，而不是一个需要学生自主学习的动态 MoE 路由网络。

### **3. 核心算法：On-Policy Distillation**

On-Policy 的关键是：学生自己生成训练轨迹，而不是完全依赖教师提供的生成答案。

\\[ y\sim p\_\theta(y|x) \\]

其中：

- \\(x\\)：输入问题。
- \\(p\_\theta\\)：学生模型。
- \\(y\\)：学生自己生成的回答。

之后，将学生的生成轨迹交给对应领域的教师，获取教师对每个 Token 的分布预测。

这样可以让教师在学生自己的生成路径上提供指导。

### **4. 为什么选择 GKD？**

论文对比了两种蒸馏思路：

| 方法              | 监督方式                  | 特点     |
| --------------- | --------------------- | ------ |
| Policy Gradient | 利用采样 Token 的概率差构造优化信号 | 监督较稀疏  |
| GKD             | 匹配教师与学生的 Token 分布     | 监督更加密集 |

作者选择 GKD，是因为在学生生成的每个前缀位置上，教师都可以提供多个候选 Token 的分布信息。

这为小模型提供了更密集的学习信号。

### **5. 为什么采用 Reverse KL？**

这是 MOPD 中非常关键的设计。

传统 Forward KL：

\\[ D\_{KL}(q_T\\|p\_\theta) \\]

Reverse KL：

\\[ D\_{KL}(p\_\theta\\|q_T) \\]

其中：

- \\(q_T\\)：教师分布。
- \\(p\_\theta\\)：学生分布。

两种目标的行为不同：

- Forward KL 更倾向于覆盖教师分布中的不同模式。
- Reverse KL 更倾向于集中在教师认为重要的高概率模式上。

对于容量有限的学生模型，作者认为 Reverse KL 更适合选择性地学习教师的优势模式。

论文进一步使用教师 Top-K 候选 Token 构建有限集合，并在集合内部重新归一化：

\\[ \ell_t = D\_{KL} \left( \bar p\_{\theta,t} \\| \bar q^T\_{d,t} \right) \\]

最终损失：

\\[ \mathcal L\_{\mathrm{MOPD}} = \mathbb E\_{(x,d),\\,y\sim p\_\theta} \left[ \frac{1}{|y|} \sum\_{t=1}^{|y|} \ell_t \right] \\]

### **6. MOPD 的完整训练流程**

**阶段一：专家能力训练**

**Code RL**

领域专家

**Math RL**

领域专家

**Knowledge RL**

领域专家

**Instruction RL**

领域专家

**阶段二：多教师蒸馏**

**SFT Student BF16**

生成自身轨迹，按领域选择教师

**GKD + Top-K Reverse KL**

整合四个领域专家能力

**阶段三：量化模型恢复**

**BF16 Self-Teacher**

冻结作为教师

**INT4 Student**

W4A16 + QAT + Self-OPD

最终得到统一的 INT4 学生模型，部署时不需要携带四个教师。

### **7. 第二阶段：Self-OPD + QAT**

MOPD 得到 BF16 学生模型后，作者还要解决量化损失。

具体流程：

1. 冻结 BF16 学生，作为 Self-Teacher。
2. 对模型进行 PTQ，初始化 INT4 学生。
3. 学生使用自身生成的轨迹。
4. 教师和学生在对应前缀位置计算 Top-K 分布。
5. 使用 Reverse KL 进行对齐。
6. 只更新 INT4 学生参数。

量化配置：

| 配置                  | 数值         |
| ------------------- | ---------- |
| Weight              | INT4       |
| Activation          | FP16       |
| Group Size          | 64         |
| 量化方式                | Asymmetric |
| Embedding / LM Head | 共享量化权重     |

**技术评价：**

MOPD 是一个将领域专家 RL 与 On-Policy 蒸馏结合的能力整合框架。

其重要性在于：教师模型负责提供领域能力，学生模型负责统一承载这些能力，而不是把多个专家模型全部放在端侧运行。

不过，MOPD 的各个组成技术并非全部原创。On-Policy Distillation、GKD、Reverse KL 和 QAT 都有既有研究基础。论文的贡献主要是将它们组合成适合小参数端侧模型的训练流程，并设计领域教师路由机制。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv+1

## **六、技术创新五：Non-Autoregressive Decision Modeling**

这一部分与前面的语言生成模型不同。

作者将 MNN-Pocket-0.3B 改造成一个专门用于决策预测的模型，命名为：

**MNN-Pocket-0.3B-Dec**

### **1. 为什么需要单独的 Decision Model？**

普通自回归语言模型生成答案，需要逐 Token 预测：

\\[ P(y|x)=\prod\_{t=1}^{T}P(y_t|x,y\_{\<t}) \\]

如果任务只是从有限候选项中选择一个结果，这种方式存在不必要的计算开销。

例如，输入一个客服场景，系统需要从给定的多个候选决策中选择合适的选项。

此时不需要生成一段自然语言，只需要输出候选项概率即可。

### **2. 模型结构**

论文采用三个主要组件：

| 组件                          | 功能              |
| --------------------------- | --------------- |
| Shared Causal Transformer   | 共享语言模型 Backbone |
| Task-specific LoRA          | 不同决策任务的参数适配     |
| Pointer-based Decision Head | 对候选选项进行打分       |

[Multi-Agent Task Allocation with Multiple Depots Using Graph Attention Pointer Network | MDPI](https://images.openai.com/static-rsc-4/WCgeA1UMtJBc59pN1lqXra7dzdjVBFAydb47xAgh9bdc8RVrH2ykLd64X6qBDrZXfu4whpI2mw-uAEZSYTfbrK19qeR5NgGp7BiP2JyKKfCWrE9o8y7PZfVChjQSDd_mi0XyHMsmUlMNuwtHSlBVvWAayNX5_VycCpjAUpULGlE?purpose=inline)

[mdpi.com](https://www.mdpi.com/2079-9292/12/16/3378?utm_source=chatgpt.com)

核心计算：

首先从决策位置读取隐藏状态：

\\[ h\_{\mathrm{dec}} \\]

然后从每个候选选项的 Readout Token 读取隐藏状态：

\\[ h_i \\]

通过线性映射得到 Query 和 Key：

\\[ q=W_Qh\_{\mathrm{dec}}+b_Q \\]

\\[ k_i=W_Kh_i+b_K \\]

最终计算每个候选项的概率：

\\[ p_i= \operatorname{softmax}\_i \left( \frac{q^\top k_i}{\sqrt{d_p}} \right) \\]

其中：

\\[ d_p=256 \\]

\\(M\\) 是有效候选项数量。

### **3. 与普通自回归生成的区别**

| 对比维度    | 普通 LLM         | MNN-Pocket-Dec |
| ------- | -------------- | -------------- |
| 输出方式    | 逐 Token 生成     | 候选项并行评分        |
| 输出空间    | 语言词表           | 有限候选集合         |
| 计算路径    | Autoregressive | 单次前向决策         |
| 输出形式    | 文本序列           | 概率分布           |
| LM Head | 需要             | 决策路径不需要        |

这里需要特别说明：

论文这一部分是基于 Kev 和 Laya 的 Non-Autoregressive Decision Modeling 相关工作进行改造，并非从零提出 Pointer Network 或非自回归决策方法。

同时，论文没有提供与主语言模型相同规模的完整 Benchmark 对比、推理延迟和决策准确率消融结果。

因此，这一部分可以视为模型架构扩展和方法适配，但目前不能据此断言其决策性能已经达到领先水平。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **七、技术创新六：MNN 端侧推理与 Speculative Decoding**

论文的另一项重要工作是将训练好的模型真正部署到移动设备。

这里需要区分两个层面：

- 模型本身的计算结构和量化方式。
- MNN 推理引擎对不同硬件的执行优化。

### **1. Prefill 和 Decode 的差异**

Transformer 推理主要分为两个阶段。

| 阶段      | 计算特点         | 主要瓶颈           |
| ------- | ------------ | -------------- |
| Prefill | 一次处理输入序列     | 矩阵计算、Attention |
| Decode  | 每次生成一个 Token | 权重读取、内存带宽、算子调度 |

作者针对不同阶段采用：

- Phase-aware Low-bit Kernels：阶段感知的低比特 Kernel。
- Fused Transformer Operators：Transformer 算子融合。
- Backend-specific Attention：硬件后端专用 Attention。
- KV Cache 优化：改善缓存访问效率。

模型通过统一的 MNN 图结构进行导出，再由不同后端执行。

需要注意：论文也指出，专用 NPU 部署可能还需要针对性图转换、校准和编译后的模型资产，并不是所有 NPU 都能直接运行同一份模型。

### **2. Speculative Decoding：DFlash2**

作者进一步采用 DFlash2 提高自回归 Decode 速度。

普通自回归生成：

```
Target Model
    ↓
Token 1
    ↓
Token 2
    ↓
Token 3
    ↓
Token 4
```

Speculative Decoding：

```
Draft Model
    ↓
一次生成多个候选 Token
    ↓
Target Model
    ↓
并行验证候选 Token
    ↓
接受或修正
```

论文的具体实现：

- Draft 模型采用 DFlash2。
- Draft Block Size = 8。
- Batch Size = 1。
- Draft 与 Target 共享 Token Embedding 和 LM Head。
- 使用 D-PACE 的位置加权训练损失。
- 使用 SpecForge 进行训练。

### **3. 实际加速效果**

论文 Table 6，INT4 Draft + INT4 Target 配置。

| 设备              | 工作负载 | 普通 Decode | Speculative | 加速比   |
| --------------- | ---- | --------- | ----------- | ----- |
| iPad M5         | Math | 435       | 709         | 1.63× |
| iPad M5         | Code | —         | 895         | 2.06× |
| iPad M5         | Chat | —         | 547         | 1.26× |
| iPad M5         | 平均   | 435       | 717         | 1.65× |
| Android 8 Gen 5 | Math | 135       | 159         | 1.17× |
| Android 8 Gen 5 | Code | —         | 186         | 1.38× |
| Android 8 Gen 5 | Chat | —         | 119         | 0.88× |
| Android 8 Gen 5 | 平均   | 135       | 155         | 1.15× |

速度单位为 Tokens/s；表格中的短横线表示该行普通 Decode 基准未在论文中单独重复列出，不能理解为零。

Speculative Decoding 在两种硬件上的平均加速比。

0×0.45×0.9×1.35×1.8×iPad M5Android 8 Gen 5

这里最值得注意的是：

**Speculative Decoding 并不保证所有任务都能加速。**

Android Chat 工作负载下降到 0.88×，说明 Draft 计算、验证开销和硬件执行效率之间存在复杂关系。

这也是论文一个比较有价值的工程结论：端侧推理优化不能只看理论计算量，必须进行真实设备、真实工作负载测试。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **八、实验结果分析：模型性能到底怎么样？**

这是评价论文技术价值最关键的部分。

我将实验分为四类：

1. 预训练模型能力。
2. 后训练模型能力。
3. MOPD 的贡献。
4. 实际端侧部署表现。

### **1. 后训练模型 Benchmark**

论文使用 11 项 Benchmark 评估模型：

| 能力类别 | Benchmark               |
| ---- | ----------------------- |
| 知识   | C-Eval、CMMLU、MMLU-Redux |
| 综合推理 | BBH                     |
| 数学   | GSM8K、MGSM-zh、MATH500   |
| 代码   | HumanEval、MBPP          |
| 指令遵循 | IFEval、IFEval-zh        |

主要对比结果：

| 模型                   | 参数量   | 平均分       |
| -------------------- | ----- | --------- |
| MNN-Pocket-0.3B      | 0.3B  | **50.00** |
| MNN-Pocket-0.3B INT4 | 0.3B  | 49.59     |
| MiniCPM4             | 0.5B  | 46.81     |
| Qwen3                | 0.6B  | 44.28     |
| ERNIE-4.5            | 0.3B  | 31.99     |
| Hunyuan              | 0.5B  | 31.22     |
| LFM2.5               | 0.35B | 31.28     |
| SmolLM2              | 0.36B | 18.43     |

论文 Table 7 中模型的 11 项 Benchmark 宏平均分。

015304560MNN-PocketMNN INT4MiniCPM4Qwen3ERNIEHunyuanLFM2.5SmolLM2

MNN-Pocket 的平均得分高于论文列出的其他对比模型。

但是不能因此认为它在所有能力上都超过其他模型。

### **2. 分领域分析**

**指令遵循**

| Benchmark | MNN-Pocket |
| --------- | ---------- |
| IFEval    | 73.20      |
| IFEval-zh | 74.59      |

表现突出

**数学推理**

| Benchmark | MNN-Pocket |
| --------- | ---------- |
| GSM8K     | 54.36      |
| MGSM-zh   | 51.20      |
| MATH500   | 35.40      |

双语数学表现较强

**代码生成**

| Benchmark | MNN-Pocket |
| --------- | ---------- |
| HumanEval | 53.66      |
| MBPP      | 37.20      |

HumanEval 表现突出

**知识与综合推理**

| Benchmark  | MNN-Pocket |
| ---------- | ---------- |
| C-Eval     | 38.86      |
| CMMLU      | 40.11      |
| MMLU-Redux | 44.00      |
| BBH        | 47.38      |

仍有提升空间

值得关注的是，MNN-Pocket 在 C-Eval 和 CMMLU 上明显不及 MiniCPM4-0.5B。

BBH 上也低于 Hunyuan-0.5B。

所以论文的真正优势是综合能力均衡，而不是每个单项都领先。

### **3. 预训练模型与后训练模型对比**

作者还比较了 Base 模型与其他预训练模型。

| 模型                    | 平均分   |
| --------------------- | ----- |
| Qwen3-0.6B Base       | 44.86 |
| Hunyuan-0.5B Pretrain | 42.60 |
| ERNIE-4.5-0.3B Base   | 34.00 |
| MNN-Pocket-0.3B Base  | 33.58 |
| LFM2.5-350M Base      | 29.86 |
| SmolLM2-360M Base     | 22.25 |
| Gemma-3-270M Base     | 16.94 |

这里可以看出：

MNN-Pocket 的基础预训练模型并不是所有对比模型中最强的。

其最终性能的大幅提升主要发生在后训练阶段。

这是论文一个非常重要的实验结论。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

### **4. MOPD 的消融结果**

这是整篇论文最有说服力的实验之一。

SFT 初始化模型与最终 MOPD 模型的对比。

| Benchmark | SFT   | MOPD  | 提升     |
| --------- | ----- | ----- | ------ |
| 11 项宏平均   | 35.79 | 50.00 | +14.21 |
| MGSM-zh   | 23.20 | 51.20 | +28.00 |
| IFEval-zh | 49.42 | 74.59 | +25.17 |
| MATH500   | 13.00 | 35.40 | +22.40 |

MOPD 前后关键任务得分变化。

SFT

MOPD

020406080平均分MGSM-zhIFEval-zhMATH500

论文报告：

- 11 项任务中有 10 项提升。
- MBPP 保持 37.20。
- 平均分从 35.79 提升到 50.00。

这说明多教师蒸馏阶段对最终模型性能贡献非常显著。

不过，这个结果验证的是整个 MOPD 阶段的效果，不能单独证明 Reverse KL、Top-K、领域路由各自贡献了多少。

如果想严格验证各个设计，需要进一步做独立消融实验，例如：

- Forward KL 与 Reverse KL。
- PG 与 GKD。
- 单教师与多教师。
- 不同教师路由方式。
- 有无 On-Policy 轨迹。

论文目前没有完整给出这些逐项消融结果。

### **5. INT4 量化效果**

| 指标           | BF16  | INT4   |
| ------------ | ----- | ------ |
| 平均 Benchmark | 50.00 | 49.59  |
| 性能下降         | —     | 0.41 分 |

从结果看，量化后基本保持了原有模型能力。

但这不是所有量化模型都能达到的效果。这里的重要因素是 Self-OPD 与 QAT 的联合训练。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **九、真实应用实验**

论文不仅进行了语言模型 Benchmark 测试，还做了两个具体应用验证。

### **1. 电商评论观点挖掘**

这是一个结构化信息抽取任务。

模型需要从商品评论中提取四项内容：

\\[ (\text{Aspect},\text{Opinion},\text{Category},\text{Polarity}) \\]

例如：

输入：

> 包装太随便了，感觉很不好。

输出：

```
[
  {
    "AspectTerms": "包装",
    "OpinionTerms": "太随便了",
    "Categories": "包装",
    "Polarities": "负面"
  },
  {
    "AspectTerms": "",
    "OpinionTerms": "很不好",
    "Categories": "整体",
    "Polarities": "负面"
  }
]
```

论文使用的数据：

- 训练集：3,229 条评论。
- 测试集：2,237 条评论。
- 训练标注：6,633 个观点四元组。
- 13 个商品属性类别。
- 3 种情感极性。

所有模型采用相同 LoRA SFT 训练配置，最终在官方测试集进行评分。

80.15 F1

| 模型         | 参数量  | F1        |
| ---------- | ---- | --------- |
| MNN-Pocket | 0.3B | **80.15** |
| Qwen3      | 1.7B | 78.59     |
| Qwen3      | 0.6B | 77.47     |
| Hunyuan    | 0.5B | 77.27     |
| ERNIE-4.5  | 0.3B | 76.73     |
| MiniCPM4   | 0.5B | 75.27     |

这个结果很有价值：

MNN-Pocket 在该任务上超过了参数量更大的 Qwen3-1.7B。

但需要注意，所有模型都使用了该任务的专门 LoRA 微调，因此它验证的是模型对特定领域任务的适配能力，而不是完全零样本的能力。

另外，论文没有留出独立开发集，测试集则使用官方隐藏标签评分。这是实验设计中需要考虑的因素。

### **2. 端侧语音助手**

作者构建了一套完整的本地语音对话系统。

系统组件：

| 模块     | 模型或技术                |
| ------ | -------------------- |
| 语音活动检测 | Silero VAD           |
| ASR    | INT8 X-ASR           |
| 语义结束检测 | Smart Turn           |
| LLM    | INT4 MNN-Pocket-0.3B |
| TTS    | MOSS-TTS-Nano        |

[Designing Voice Assistants: STT, LLM, TTS, Tools, and Latency Budget - Smallest.ai](https://images.openai.com/static-rsc-4/tILvSz3yA70IZX__QtddKFzgsxFQcaGQ6ZNA1KadDHrAFeb9s9s9qwfPXW3P2aj7b8RGDS1f_M3sNku5ETuFBvqz0pq9_NeW_Il9wvw1w3kqMFUEMQZ14B9znatvorCMHBPze3Cg1jl_aUoM-8UiHYJItqY2Dhzv0zmVcXXPUZ4?purpose=inline)

[smallest.ai](https://smallest.ai/blog/designing-voice-assistants-stt-llm-tts-tools-and-latency-budget?utm_source=chatgpt.com)

系统采用异步处理：

1. 用户语音进入音频前端。
2. VAD 判断语音活动。
3. ASR 进行流式转录。
4. Smart Turn 判断语义是否完整。
5. LLM 开始流式生成。
6. TTS 对文本分块合成语音。
7. 播放与生成异步进行。
8. 用户插话时取消正在执行的生成、合成和播放。

### **3. 真实设备表现**

| 指标         | iPhone 13 Pro | iPad M5 | Android 8 Gen 5 |
| ---------- | ------------- | ------- | --------------- |
| 模型及系统存储    | 2018MB        | 2018MB  | 2018MB          |
| 峰值内存       | 1591MB        | 1858MB  | 1704MB          |
| ASR RTF    | 0.073         | 0.047   | 0.045           |
| LLM Decode | 130.2         | 324.9   | 231.7           |
| TTS RTF    | 0.653         | 0.366   | 0.651           |
| TTFT P50   | 568ms         | 472ms   | 523ms           |
| TTFA P50   | 1055ms        | 600ms   | 935ms           |

其中：

- RTF 是 Real-Time Factor，低于 1 表示处理速度快于音频实时播放速度。
- TTFT 是首个文本 Token 的响应时间。
- TTFA 是首个音频片段的响应时间。
- 峰值内存是完整语音系统的内存，不只是 LLM。

论文还在 VoiceBench 上评估语音对话能力，MNN-Pocket 达到 45.44 的总体得分，高于所列第二名 LFM2.5-350M 的 43.27。

**结论：** 论文证明了 300M 级别语言模型可以作为完整移动端语音助手的语言核心，但完整系统仍然需要约 1.6～1.9GB 峰值内存。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **十、论文局限性与批判性分析**

这部分是判断论文研究质量和技术价值的重要依据。

我认为主要存在六个方面的局限。

### **1. 模型基础能力仍然有限**

尽管后训练后的平均成绩达到 50.00，但知识和复杂推理仍然存在明显短板。

例如：

- C-Eval：38.86。
- CMMLU：40.11。
- MMLU-Redux：44.00。
- BBH：47.38。

与更大模型相比，知识覆盖和复杂推理能力仍有差距。

作者也明确承认知识密集型任务和复杂推理仍是未来需要解决的问题。

### **2. 缺乏足够完整的算法消融实验**

论文提出了多项技术组合：

- 多维度数据工程。
- Proxy Training。
- SFT Loop Engine。
- 多教师 RL。
- GKD。
- Reverse KL。
- Self-OPD。
- QAT。

但目前最直接的消融结果主要是 SFT 与 MOPD 的整体比较。

尚不足以明确回答：

- Reverse KL 比 Forward KL 好多少？
- 多教师比单教师好多少？
- SFT Loop Engine 独立贡献多少？
- Tokenizer 裁剪对模型质量的实际影响是多少？
- QAT 与 Self-OPD 各自贡献多少？

因此，论文证明了整套训练方案有效，但没有完全证明每一个设计都是必要的。

### **3. 预训练数据复现难度较高**

4.1T Tokens 的训练规模很大。

论文公开了数据分类体系、训练阶段、学习率和部分数据处理方法，但没有公开完整的原始训练数据和全部数据配比细节。

此外，预训练训练时间达到约 10～11 周，使用 32 张 GPU。

因此，完整复现成本较高。

### **4. 端侧效率对硬件依赖明显**

论文在 iPad M5 和 Snapdragon 8 Gen 5 上进行测试。

不同硬件后端表现差异较大。

例如：

- iPad Metal Decode：466 Tokens/s。
- Android OpenCL Decode：138 Tokens/s。
- Android CPU Decode：251 Tokens/s。

因此，不能将 466 Tokens/s 作为所有手机都能达到的性能。

### **5. 长上下文能力验证不充分**

模型支持 32K Context，但论文没有充分展示：

- 32K 长文本检索准确率。
- Needle-in-a-Haystack 类测试。
- 长上下文推理能力。
- 长上下文条件下的实际 Decode 性能。
- 不同上下文长度下的内存变化曲线。

因此，32K 更适合理解为模型的上下文支持规格，而不是长上下文能力已经得到充分验证。

### **6. 应用评估范围有限**

论文主要进行了两个应用实验：

- 电商评论观点挖掘。
- 端侧语音助手。

这两个应用能够证明模型具有一定的实际使用价值，但还不足以全面验证模型在开放领域复杂任务中的可靠性。

作者也指出，目前评测主要集中在中英文、有限应用和有限硬件平台上。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **十一、论文真正的学术与技术贡献**

最后，我把论文的贡献分成三个层次，避免将工程整合误认为算法原创。

### **第一层：模型与训练体系创新**

| 技术                                 | 论文贡献                  | 创新性质        |
| ---------------------------------- | --------------------- | ----------- |
| Architecture-Tokenizer Co-design   | 硬件约束下联合优化模型规模和词表      | 系统设计创新      |
| Multi-dimensional Data Engineering | 五维数据分类和动态配比搜索         | 数据工程创新      |
| SFT Loop Engine                    | 自动失败分析、数据合成和训练迭代      | 训练流程创新      |
| MOPD                               | 多教师领域路由与 On-Policy 蒸馏 | 方法组合与训练框架创新 |
| Self-OPD + QAT                     | BF16 教师指导 INT4 学生恢复能力 | 量化训练方案创新    |

### **第二层：推理系统工程创新**

| 技术                         | 主要贡献               |
| -------------------------- | ------------------ |
| MNN Low-bit Kernels        | 优化低比特计算            |
| Fused Operators            | 减少算子调用开销           |
| Backend-specific Attention | 针对不同硬件优化 Attention |
| DFlash2                    | 提高自回归 Decode 吞吐量   |

### **第三层：实验验证贡献**

1. 证明 300M 参数模型可以通过高质量数据和系统化后训练获得较强的综合能力。
2. 验证多教师 On-Policy 蒸馏能够显著提升小模型多领域能力。
3. 验证 Self-OPD + QAT 可以在 INT4 部署下基本保持 BF16 性能。
4. 验证 MNN-Pocket 可以运行于真实移动设备。
5. 验证该模型可以作为完整端侧语音交互系统的语言核心。

## **十二、最终评价**

## **论文综合评价**

**研究方向价值**

高

**工程实现价值**

很高

**训练体系完整性**

很高

**算法原创性**

中等

**实验完整性**

有待加强

**独立复现难度**

较高

### **我认为论文最重要的三个结论**

**第一：小模型的性能提升不能只依赖模型架构。**

在 300M 参数规模下，数据工程、训练阶段设计和后训练策略对最终模型能力具有非常重要的影响。

MNN-Pocket 的 Base 模型平均分为 33.58，而后训练模型达到 50.00，说明后训练在这套方案中发挥了关键作用。

**第二：多教师 On-Policy 蒸馏是论文最值得关注的训练方法。**

作者将四个领域专家的能力整合到一个统一的小模型中，平均成绩提升 14.21 分。

这比单纯压缩模型或降低权重精度更有研究价值。

**第三：模型与推理引擎协同设计是端侧 LLM 的重要发展方向。**

论文不仅优化模型参数，还考虑 Tokenizer、量化方式、Attention、KV Cache、Kernel 和硬件后端。

最终在 iPad M5 上实现 173MB 部署体积和 466 Tokens/s Decode，说明系统级协同优化能够带来实际收益。

### **最终结论**

我对这篇论文的定位是：

**一篇以端侧小语言模型为目标，覆盖模型架构、预训练数据工程、后训练算法、低比特量化和移动端推理的综合性技术报告。**

它最大的贡献不是提出某一个颠覆性的全新算法，而是将多项已有技术和自主设计的训练流程整合成一套完整的端侧模型开发体系，并通过 Benchmark 和真实移动设备部署进行验证。

如果从研究价值排序，我认为：

1. **MOPD：** 最值得深入研究的训练方法。
2. **Architecture-Tokenizer Co-design：** 最值得关注的小模型结构设计。
3. **SFT Loop Engine：** 最值得关注的数据迭代训练体系。
4. **Self-OPD + QAT：** 最值得关注的量化能力保持方法。
5. **MNN Runtime + DFlash2：** 最值得关注的端侧推理工程优化。

论文原文及资源：

- [arXiv 完整论文](https://arxiv.org/html/2611.12311?utm_source=chatgpt.com)
- [PDF 原文](https://arxiv.org/pdf/2611.12311?utm_source=chatgpt.com)
- [MNN GitHub](https://github.com/alibaba/MNN?utm_source=chatgpt.com)
- [Hugging Face 模型资源](https://huggingface.co?utm_source=chatgpt.com)

**一句话概括：这篇论文真正展示的是，如何通过数据、训练、模型结构、量化和推理系统的联合优化，让一个 300M 参数模型具备较强的综合能力，并真正运行在移动设备上。**