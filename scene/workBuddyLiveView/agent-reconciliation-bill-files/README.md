# 全年对账 Agent 场景账单数据

本数据包按用户提供的设计截图构造：HarmonyOS × Agent「实况窗交互：查看进度、做决定、补充依据」。

**所有商户、账户、账单、金额和流水均为虚构测试数据，不对应真实交易。**

## 文件结构
- `data.json`：年度账单汇总、月度状态，复现已完成8个月、当前核对9月
- `monthly_bills.csv`：1-12月账单和回款对账表
- `transactions.json`：订单付款、跨月退款、银行到账差异等流水
- `scenarios.json`：三种实况窗交互的场景输入和 Agent 预期行为
- `bills/`：每月模拟账单 PDF
- `refunds/`：跨月退款凭证 PDF
- `receipts/`：银行到账凭证 PDF
- `supplementary/`：待补充协议/说明模板

## Claude CLI 验证提示
请阅读 README、data.json、monthly_bills.csv、transactions.json 和 scenarios.json。
基于数据演示设计图三种交互：
1. 展示全年核对进度，列出月份状态和异常；
2. 对6月付款、7月退款的跨月归属给出选项，等待用户决策，不要自行定规则；
3. 对9月620元差额及跨月退款缺少的依据，提出补充材料请求。
金额计算需可追溯到具体账单和流水。请输出待核问题、证据引用和下一步动作。
