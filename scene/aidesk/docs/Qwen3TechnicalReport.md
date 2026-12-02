# **Qwen3 Technical Report（arXiv:2505.09388）论文分析**

本次仅分析论文自身的研究内容，不结合其他模型、端侧部署方案或具体项目进行延伸。

**论文名称：** Qwen3 Technical Report\
**论文编号：** arXiv:2505.09388\
**研究团队：** Qwen Team\
**发布时间：** 2025 年 5 月 14 日\
**研究主题：** 大语言模型架构、预训练、后训练、强化学习、知识蒸馏及模型评测。

## **一、研究背景与研究目标**

Qwen3 是通义千问团队推出的新一代大语言模型系列。

论文主要试图解决以下几个问题：

1. 如何通过模型架构和训练方法提升语言模型的综合能力？
2. 如何让模型同时具备快速响应和复杂推理能力？
3. 如何通过强化学习进一步提升模型的数学、代码和逻辑推理能力？
4. 如何将大模型的能力迁移到小参数模型？
5. 如何在模型性能、推理成本和计算效率之间取得平衡？

论文的主要贡献可以概括为：

- 发布 Dense 和 Mixture-of-Experts（MoE）两类模型。
- 提出 Thinking Mode 与 Non-thinking Mode 的统一模型设计。
- 采用大规模、多阶段预训练。
- 通过多阶段后训练和强化学习提升模型能力。
- 引入 Strong-to-Weak Distillation，增强小模型能力。
- 对不同规模模型进行系统性基准测试。

## **二、Qwen3 模型架构**

### **2.1 模型系列**

论文发布了 8 个模型：

| 模型              | 类型    | 总参数量 | 激活参数量 |
| --------------- | ----- | ---- | ----- |
| Qwen3-0.6B      | Dense | 0.6B | 0.6B  |
| Qwen3-1.7B      | Dense | 1.7B | 1.7B  |
| Qwen3-4B        | Dense | 4B   | 4B    |
| Qwen3-8B        | Dense | 8B   | 8B    |
| Qwen3-14B       | Dense | 14B  | 14B   |
| Qwen3-32B       | Dense | 32B  | 32B   |
| Qwen3-30B-A3B   | MoE   | 30B  | 3B    |
| Qwen3-235B-A22B | MoE   | 235B | 22B   |

Dense 模型采用稠密网络结构，每个 Token 都经过模型的全部主要网络层。

MoE 模型则通过专家路由机制，让每个 Token 仅激活部分专家网络。

论文同时关注模型参数规模和实际激活参数规模，以探索不同计算预算下的模型能力。

### **2.2 核心架构技术**

Qwen3 延续 Transformer 架构，并使用多项技术：

| 技术      | 英文名称                           | 主要作用                 |
| ------- | ------------------------------ | -------------------- |
| GQA     | Grouped Query Attention        | 降低注意力计算及 KV Cache 开销 |
| RoPE    | Rotary Position Embedding      | 提供位置信息               |
| RMSNorm | Root Mean Square Normalization | 稳定网络训练               |
| SwiGLU  | SwiGLU Activation              | 提升前馈网络表达能力           |
| QK-Norm | Query-Key Normalization        | 改善注意力计算稳定性           |
| MoE     | Mixture of Experts             | 通过专家路由实现稀疏激活         |

其中，GQA 通过多个 Query Head 共享 KV Head，降低 KV Cache 规模；MoE 则通过专家选择机制减少每个 Token 的激活计算量。

## **三、预训练方法（Pre-training）**

论文将预训练分为三个阶段。

### **3.1 预训练数据**

Qwen3 使用约 **36T Tokens** 的训练数据，覆盖 119 种语言和方言。

主要数据类型包括：

- 通用文本与知识数据。
- 数学、科学、技术和工程数据（STEM）。
- 编程代码数据。
- 逻辑推理数据。
- 多语言数据。
- 合成训练数据。
- PDF 文档提取的高质量文本。

数据构建方面，论文介绍了两项重要工作：

**第一，多模态辅助文本提取。**

利用 Qwen2.5-VL 从大量 PDF 类文档中提取文本，再通过 Qwen2.5 对提取结果进行质量优化。

**第二，领域模型生成合成数据。**

利用 Qwen2.5、Qwen2.5-Math 和 Qwen2.5-Coder 等模型生成教材、问答、指令和代码数据。

另外，研究团队对超过 30T Tokens 的数据进行了多维度标注，包括教育价值、领域、主题和安全性，并通过小规模代理模型实验优化数据混合比例。

### **3.2 三阶段预训练流程**

1. **General Stage（通用能力阶段）**
   # **30T+**
   序列长度：4096 Tokens

   目标：学习语言能力、世界知识和多语言基础能力。
2. **Reasoning Stage（推理能力阶段）**
   # **约 5T**
   序列长度：4096 Tokens

   目标：提高 STEM、代码、数学和推理数据的占比，增强模型的复杂问题处理能力。
3. **Long Context Stage（长上下文阶段）**
   # **32K**
   数千亿级 Tokens

   目标：扩展模型上下文长度，训练数据中 75% 的文本长度为 16K～32K，25% 为 4K～16K。

长上下文阶段还采用了：

- 将 RoPE Base Frequency 从 10,000 提升至 1,000,000。
- 使用 ABF 技术。
- 引入 YaRN。
- 引入 Dual Chunk Attention（DCA）。

这些方法共同提高模型处理长文本的能力。

### **3.3 预训练实验结果**

论文使用 15 项基准测试评估基础模型，主要覆盖：

| 评估维度  | 代表性数据集                         |
| ----- | ------------------------------ |
| 通用知识  | MMLU、MMLU-Pro、BBH、SuperGPQA    |
| 数学与科学 | GPQA、GSM8K、MATH                |
| 代码能力  | EvalPlus、MultiPL-E、MBPP、CRUX-O |
| 多语言能力 | MGSM、MMMLU、INCLUDE             |

其中一个重要结论是：Qwen3 在相近参数规模下，相比 Qwen2.5 有明显提升。

例如：

- Qwen3-1.7B Base 的综合表现接近 Qwen2.5-3B Base。
- Qwen3-4B Base 的表现接近 Qwen2.5-7B Base。
- Qwen3-8B Base 的表现接近 Qwen2.5-14B Base。
- Qwen3-32B Base 的表现接近 Qwen2.5-72B Base。

这种提升在数学、STEM、代码和推理任务上尤其明显。

**论文的预训练结论：** 数据规模、数据质量、数据配比和训练阶段设计共同决定模型能力，并非仅依靠增加参数量就能取得性能提升。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv+1



## **四、后训练方法（Post-training）**

这是论文的核心技术章节。

Qwen3 的后训练有两个主要目标：

1. Thinking Control：统一思考模式与非思考模式，并控制推理过程。
2. Strong-to-Weak Distillation：将大模型能力迁移到小模型，降低小模型训练成本。

论文将旗舰模型的后训练分成四个阶段。

## **Qwen3 四阶段后训练流程**

1. **Long-CoT Cold Start**

   推理能力建立

   使用高质量长链式推理数据进行监督微调，使模型掌握复杂问题的推理模式。
2. **Reasoning RL**

   强化学习优化

   使用 GRPO 强化学习，提升数学、代码和逻辑推理能力。
3. **Thinking Mode Fusion**

   双模式融合

   通过持续 SFT，将 Thinking 和 Non-thinking 两种模式融合进同一个模型。
4. **General RL**

   通用能力对齐

   通过多任务奖励机制，增强指令遵循、格式遵循、偏好对齐和 Agent 能力。

### **4.1 第一阶段：Long-CoT Cold Start**

Long-CoT 指 Long Chain-of-Thought，即长链式思维训练。

研究团队首先构建数学、代码、逻辑推理和 STEM 领域的数据集。

数据筛选分为两个环节。

**Query Filtering：问题筛选**

- 排除无法验证答案的问题。
- 排除包含多个复杂子问题的问题。
- 排除普通文本生成类问题。
- 排除不需要 CoT 就能轻松回答的问题。
- 对问题进行领域分类。

**Response Filtering：回答筛选**

使用 QwQ-32B 生成多个候选回答，并进行质量过滤。

主要排除：

- 最终答案错误的回答。
- 存在大量重复内容的回答。
- 仅靠猜测而缺乏合理推理的回答。
- 推理过程与最终答案不一致的回答。
- 语言混乱或风格异常的回答。
- 可能与验证集样本过度相似的回答。

这一阶段有一个值得注意的设计：研究团队并没有追求尽可能多的训练数据，而是强调高质量数据，并尽量减少冷启动训练样本和训练步数。

其目的在于让模型先学会基本推理模式，为后续强化学习保留优化空间。

### **4.2 第二阶段：Reasoning RL**

这一阶段采用 GRPO（Group Relative Policy Optimization）。

研究团队构建了 3,995 组 Query-Verifier 数据对。

训练数据满足四项条件：

1. 不与冷启动训练数据重复。
2. 对冷启动模型而言具有可学习性。
3. 尽可能具有挑战性。
4. 覆盖广泛的子领域。

训练方面，论文强调：

- 使用较大的 Batch Size。
- 对每个 Query 进行较多次 Rollout。
- 使用 Off-policy Training 提高样本效率。
- 控制模型熵，平衡探索和利用。

论文报告，Qwen3-235B-A22B 在 170 个 RL 训练步骤后，AIME'24 成绩从 70.1 提升到 85.1。

这说明强化学习能够在一定程度上继续挖掘模型已有的推理能力。

### **4.3 第三阶段：Thinking Mode Fusion**

这是 Qwen3 最具代表性的设计之一。

传统方案通常需要分别训练：

- 一个负责普通对话的模型。
- 一个负责复杂推理的模型。

Qwen3 希望将两种能力融合在同一个模型中。

具体使用两种模式：

| 模式           | 特征              |
| ------------ | --------------- |
| Thinking     | 先生成推理内容，再生成最终回答 |
| Non-thinking | 不展开推理，直接输出回答    |

论文通过持续 SFT 进行融合。

**训练数据构建**

Thinking 数据使用第二阶段 RL 模型，通过 Rejection Sampling 生成。

Non-thinking 数据覆盖：

- 代码。
- 数学。
- 指令遵循。
- 多语言任务。
- 创意写作。
- 问答。
- 角色扮演。

同时使用自动生成的 Checklist 对 Non-thinking 数据进行质量评估。

**Chat Template 设计**

论文引入两个控制标记：

```
/think
/no_think
```

Thinking 模式：

```
User:
问题 /think

Assistant:
<think>
推理内容
</think>
最终答案
```

Non-thinking 模式：

```
User:
问题 /no_think

Assistant:
<think>
</think>
直接输出答案
```

值得注意的是，Non-thinking 模式仍然保留空的 Thinking Block，以保持模型内部输出格式的一致性。

### **4.4 Thinking Budget**

Thinking Budget 是 Thinking Mode Fusion 产生的另一项能力。

它允许用户控制模型的推理 Token 数量。

论文的实现方式并不是训练一个独立的预算预测器，而是：

1. 让模型先正常生成 Thinking 内容。
2. 监控已经生成的 Thinking Token 数量。
3. 达到用户设定的阈值时，手动插入停止推理指令。
4. 让模型基于已有推理内容直接输出最终答案。

论文指出，这种能力并非通过专门的预算训练获得，而是在双模式融合后自然形成。

### **4.5 第四阶段：General RL**

这一阶段主要解决模型的通用能力和稳定性问题。

研究团队设计了覆盖 20 多项任务的奖励系统。

包括五类能力：

| 能力                    | 主要目标            |
| --------------------- | --------------- |
| Instruction Following | 准确遵循用户指令        |
| Format Following      | 按照指定格式输出        |
| Preference Alignment  | 提高回答的帮助性和自然性    |
| Agent Ability         | 正确调用工具并完成多轮交互   |
| Specialized Scenarios | 提高 RAG 等特定场景的表现 |

奖励函数主要分为三类：

**1. Rule-based Reward**

根据规则判断输出是否正确，适合数学答案、格式和指令遵循等任务。

**2. Model-based Reward with Reference Answer**

提供参考答案，再由 Qwen2.5-72B-Instruct 评估模型回答。

**3. Model-based Reward without Reference Answer**

利用人类偏好数据训练奖励模型，不要求每个问题都有标准答案。

这三种奖励机制分别处理可验证任务、有参考答案任务和开放式任务。

### **4.6 第五个重要环节：Strong-to-Weak Distillation**

需要区分：这不是旗舰模型四阶段训练流程中的第五阶段，而是专门面向轻量模型设计的另一条后训练路线。

论文将其应用于：

- Qwen3-0.6B
- Qwen3-1.7B
- Qwen3-4B
- Qwen3-8B
- Qwen3-14B
- Qwen3-30B-A3B

蒸馏过程分为两个阶段。

**第一阶段：Off-policy Distillation**

教师模型分别生成 Thinking 和 Non-thinking 模式的回答。

学生模型使用这些回答进行训练，学习基础推理能力和模式切换能力。

**第二阶段：On-policy Distillation**

具体过程：

1. 采样训练 Prompt。
2. 学生模型自行生成 Thinking 或 Non-thinking 序列。
3. 使用教师模型 Qwen3-32B 或 Qwen3-235B-A22B 提供对应位置的 Logits。
4. 通过 KL Divergence 对齐学生模型与教师模型的输出分布。

论文给出的蒸馏目标可以表示为：

\\[ \mathcal{L}\_{KD} = D\_{KL}(P_T\parallel P_S) \\]

其中：

- \\(P_T\\)：教师模型的概率分布。
- \\(P_S\\)：学生模型的概率分布。

它与单纯模仿教师模型生成的答案不同，学生模型在自己的生成路径上接受教师模型指导。

这一方法的核心价值在于减少学生模型自身生成分布与教师训练样本之间的偏差。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **五、实验结果与性能分析**

论文分别对预训练模型和后训练模型进行了实验。

### **5.1 旗舰模型 Qwen3-235B-A22B**

论文 Table 11、12 分别比较 Thinking 和 Non-thinking 模式。

部分 Thinking 模式结果：

| Benchmark        | Qwen3-235B-A22B |
| ---------------- | --------------- |
| MMLU-Redux       | 92.7            |
| GPQA-Diamond     | 71.1            |
| C-Eval           | 89.6            |
| MATH-500         | 98.0            |
| AIME'24          | 85.7            |
| AIME'25          | 81.5            |
| LiveCodeBench v5 | 70.7            |
| BFCL v3          | 70.8            |

部分 Non-thinking 模式结果：

| Benchmark        | Qwen3-235B-A22B |
| ---------------- | --------------- |
| MMLU-Redux       | 89.2            |
| GPQA-Diamond     | 62.9            |
| C-Eval           | 86.1            |
| MATH-500         | 91.2            |
| AIME'24          | 40.1            |
| AIME'25          | 24.7            |
| LiveCodeBench v5 | 35.3            |
| BFCL v3          | 68.0            |

可以观察到：

- Thinking 模式在数学和复杂推理任务上优势明显。
- Non-thinking 模式仍然保留了较强的知识和指令能力。
- 两种模式的性能差距取决于具体任务，并非所有任务都需要 Thinking。

### **5.2 Qwen3-32B 实验结果**

Qwen3-32B 是论文中最大的 Dense 模型。

Thinking 模式：

| Benchmark        | Qwen3-32B |
| ---------------- | --------- |
| MMLU-Redux       | 90.9      |
| GPQA-Diamond     | 68.4      |
| C-Eval           | 87.3      |
| MATH-500         | 97.2      |
| AIME'24          | 81.4      |
| AIME'25          | 72.9      |
| BFCL v3          | 70.3      |
| LiveCodeBench v5 | 65.7      |

论文指出，Qwen3-32B Thinking 在 23 项比较指标中的 17 项超过 QwQ-32B。

同时，在 Non-thinking 模式下，Qwen3-32B 的综合表现也很强。

这说明 Thinking Mode Fusion 不仅增强推理能力，也没有明显牺牲普通任务能力。

### **5.3 小模型实验结果**

论文对 Qwen3-8B、4B、1.7B 和 0.6B 进行了评估。

以下为 Table 19 中的 Thinking 模式结果：

| Benchmark        | 0.6B | 1.7B |
| ---------------- | ---- | ---- |
| MMLU-Redux       | 51.6 | 70.7 |
| GPQA-Diamond     | 32.0 | 42.4 |
| C-Eval           | 47.6 | 67.0 |
| IFEval           | 50.2 | 64.1 |
| MATH-500         | 76.7 | 89.8 |
| AIME'24          | 22.9 | 32.9 |
| AIME'25          | 12.7 | 19.0 |
| BFCL v3          | 32.4 | 40.1 |
| LiveCodeBench v5 | 28.6 | 32.7 |

从数据可以看出：

1. 1.7B 相比 0.6B，在大多数任务上有明显提升。
2. 小模型通过后训练也能够具备一定数学、代码和推理能力。
3. 小模型与旗舰模型仍然存在明显性能差距。
4. 参数规模和后训练质量共同影响最终表现。

需要说明：这里列出的是论文 Table 19 的 Thinking 模式结果，不能与预训练 Base 模型结果混为一谈。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **六、关键消融实验与进一步讨论**

这一部分是论文中非常重要的内容，因为它不仅展示模型最终成绩，还尝试分析不同训练阶段分别带来了什么效果。

### **6.1 Thinking Budget 的有效性**

论文通过调整 Thinking Budget，观察模型在数学、代码和 STEM 任务上的表现变化。

实验结果显示：

- 推理 Token 数量增加，模型整体表现呈现持续提升趋势。
- Thinking Budget 越大，模型越有机会探索复杂问题的不同解法。
- 超过 32K 的输出长度是否还能带来收益，论文认为值得进一步研究。

这说明推理能力不仅取决于模型参数，也受到推理阶段计算资源分配的影响。

但增加推理 Token 不代表所有任务都会得到同等收益。

### **6.2 On-policy Distillation 与强化学习的对比**

这是论文中最有说服力的一组消融实验。

实验对象为 Qwen3-8B，比较两种训练方式：

- Off-policy Distillation + Reinforcement Learning。
- Off-policy Distillation + On-policy Distillation。

论文 Table 21，数字为准确率百分比；括号内为 Pass\@64。

| 指标            | Off-policy | + RL   | + On-policy |
| ------------- | ---------- | ------ | ----------- |
| AIME'24       | 55.0       | 67.6   | **74.4**    |
| AIME'25       | 42.8       | 55.5   | **65.5**    |
| MATH-500      | 92.4       | 94.8   | **97.0**    |
| LiveCodeBench | 42.0       | 52.9   | **60.3**    |
| MMLU-Redux    | 86.4       | 86.9   | **88.3**    |
| GPQA-Diamond  | 55.6       | 61.3   | **63.3**    |
| GPU Hours     | —          | 17,920 | **1,800**   |

On-policy 蒸馏与强化学习的计算成本

Qwen3-8B 实验，GPU 小时数，越低越好。

05,00010,00015,00020,000RLOn-policy

主要结论：

1. On-policy 蒸馏在该实验中的所有六项指标上均取得最高成绩。
2. GPU 小时数约为强化学习方案的十分之一。
3. AIME'24 和 AIME'25 的 Pass\@64 也进一步提升。
4. 相比之下，单纯强化学习没有提升 Pass\@64。

这意味着教师模型不仅能帮助学生模型提高当前回答质量，还能帮助学生模型拓展潜在的推理探索空间。

需要注意，该实验只针对数学和代码相关问题进行比较，不能据此断言 On-policy 蒸馏在所有任务上都优于强化学习。

### **6.3 Thinking Mode Fusion 和 General RL 的效果**

论文使用 Qwen3-32B 对后训练的不同阶段进行了消融。

结果显示：

| 指标            | Stage 2 | Stage 3 Thinking | Stage 4 Thinking |
| ------------- | ------- | ---------------- | ---------------- |
| LiveBench     | 68.6    | 70.9             | 74.9             |
| Arena-Hard    | 86.8    | 89.4             | 93.8             |
| CounterFactQA | 50.4    | 61.3             | 68.1             |
| IFEval        | 73.0    | 78.4             | 85.0             |
| ToolUse       | 63.3    | 70.4             | 85.5             |
| MMLU-Redux    | 91.4    | 91.0             | 90.9             |
| AIME'24       | 83.8    | 81.9             | 81.4             |

可以看到两个重要现象。

**第一，通用能力显著增强。**

Stage 3 和 Stage 4 对指令遵循、工具调用、通用回答质量都有积极作用。

ThinkFollow 的模式切换准确率也从 Stage 3 的 88.7 提升到 Stage 4 的 98.9。

**第二，专业推理能力出现一定退化。**

AIME'24 从 Stage 2 的 83.8 降至 Stage 4 的 81.4。

LiveCodeBench 也从 68.4 降至 65.7。

论文推测，这可能是因为训练数据扩展到更多通用任务后，模型的部分专业推理能力受到影响。

研究团队接受了这一性能权衡，以换取更全面的模型能力。

这是一项很有价值的实验结论：**多任务能力融合并不一定使每一项专业能力都得到提升。**

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **七、长上下文与多语言能力**

论文附录还补充了两方面的实验。

### **7.1 长上下文能力**

使用 RULER Benchmark 进行测试，覆盖 4K、8K、16K、32K、64K 和 128K。

Qwen3-235B-A22B 的结果：

| 上下文长度 | Non-thinking | Thinking |
| ----- | ------------ | -------- |
| 4K    | 97.7         | 95.1     |
| 8K    | 97.2         | 94.8     |
| 16K   | 96.4         | 93.0     |
| 32K   | 95.1         | 92.3     |
| 64K   | 93.3         | 92.0     |
| 128K  | 90.6         | 86.0     |

这里有两个结论：

- Non-thinking 模式在长上下文检索任务上表现更好。
- Thinking 模式在这类任务上没有明显优势，甚至可能干扰信息检索。

论文认为，长文本检索任务并不一定需要复杂推理，未来仍需进一步改善 Thinking 模式下的长上下文能力。

### **7.2 多语言能力**

Qwen3 将支持语言从 Qwen2.5 的 29 种扩大到 119 种语言和方言。

论文通过以下数据集进行测试：

- Multi-IF
- INCLUDE
- MMMLU
- MT-AIME2024
- PolyMath
- MLogiQA
- Belebele

其中 Belebele 测试覆盖 80 种语言。

实验显示，Qwen3 在多语言知识理解、指令遵循、数学和逻辑推理方面整体表现较强。

不过，不同语言之间的性能并不完全均衡，低资源语言仍存在提升空间。

[image](https://www.google.com/s2/favicons?domain=https://arxiv.org\&sz=32)

arXiv

## **八、论文的主要创新点总结**

从整篇论文来看，我将其创新归纳为五个方面。

| 创新点                         | 核心内容                   | 论文贡献          |
| --------------------------- | ---------------------- | ------------- |
| Dense + MoE                 | 两种模型架构并行发展             | 扩展参数规模和计算效率选择 |
| 三阶段预训练                      | 通用、推理、长上下文             | 系统化提升基础模型能力   |
| 四阶段后训练                      | CoT、RL、模式融合、General RL | 统一推理与通用能力     |
| Thinking Budget             | 控制推理 Token 数量          | 实现推理计算资源调节    |
| Strong-to-Weak Distillation | Off-policy + On-policy | 降低轻量模型训练成本    |

其中，我认为最具有研究意义的三项是：

**1. Thinking Mode Fusion**

不是将推理模型和普通对话模型简单拼接，而是通过统一训练数据和 Chat Template，让一个模型掌握两种运行模式。

**2. On-policy Distillation**

不只是模仿教师模型的标准答案，而是利用教师模型指导学生模型自己的生成路径。

**3. Thinking Budget**

把推理计算资源从固定配置转化为可控制的变量，探索计算量和推理性能之间的关系。

## **九、论文的局限性与不足**

从论文自身的实验和研究设计来看，还存在以下值得注意的问题。

### **9.1 训练成本仍然非常高**

论文虽然提出了降低小模型训练成本的蒸馏方案，但教师模型仍然需要较强的计算资源。

On-policy 蒸馏也需要同时进行学生生成和教师模型评估。

因此，训练成本降低并不意味着整体训练过程已经足够轻量。

### **9.2 Thinking Budget 的效果具有任务依赖性**

增加推理 Token 能够提升部分复杂任务的表现，但不能保证简单知识问答、检索和普通指令任务同样受益。

论文的长上下文实验也说明，过多推理内容可能干扰部分任务。

### **9.3 通用能力增强可能损害专业能力**

Table 22 的消融结果已经展示了这一问题。

General RL 能够提高通用能力，但数学和代码等专业能力可能出现一定程度的下降。

这表明多任务后训练需要处理不同能力之间的平衡。

### **9.4 小模型的能力仍然存在明显差距**

尽管 Strong-to-Weak Distillation 显著改善了小模型性能，但 0.6B、1.7B 与大型模型之间仍存在明显差距。

蒸馏能够迁移知识，但不能完全消除模型容量限制。

### **9.5 实验覆盖范围存在局限**

论文主要评估通用知识、数学、代码、推理、Agent 和多语言能力。

实验结果不能代表所有现实任务，也不能证明模型在所有专业领域都具有同样的能力。

## **十、最终总结**

**Qwen3 Technical Report 的核心贡献，是建立了一套将大规模预训练、推理强化学习、双模式融合和强到弱知识蒸馏结合起来的完整模型训练体系。**

从研究价值来看：

- 架构方面：Dense 和 MoE 两种架构覆盖不同规模的模型需求。
- 预训练方面：36T Tokens 和三阶段训练提高基础能力。
- 后训练方面：四阶段训练建立推理能力并增强通用能力。
- 推理方面：Thinking Mode 和 Thinking Budget 提供可控制的推理机制。
- 蒸馏方面：Off-policy 和 On-policy 组合，提高小模型能力和训练效率。
- 实验方面：通过大量 Benchmark 和消融实验验证各个训练阶段的作用。

**论文最值得关注的研究结论有三个：**

1. 模型能力提升不只是参数规模问题，数据质量和训练策略同样重要。
2. 推理能力可以通过强化学习和推理预算进行进一步增强，但不同任务需要不同的计算投入。
3. 强教师模型通过 On-policy Distillation 指导学生模型，可以在论文所测试的数学和代码任务上，以显著较低的训练成本获得优于强化学习的结果。

论文地址：[Qwen3 Technical Report — arXiv HTML 原文](https://arxiv.org/html/2505.09388?utm_source=chatgpt.com)。以上分析以该论文正文和附录为依据，没有引入其他论文或外部项目方案。