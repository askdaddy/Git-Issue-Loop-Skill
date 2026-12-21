# Intake：第三方 Issue 接入记录

阶段: [T] Intake | Issue: #N | 角色: PM
intake-status: pending / pending-handoff / complete（保留一个）

## 输入与来源
- 仓库、Issue 编号与目标类型核验：
- 来源：Skill / external / unknown；可核验证据（不只看作者）：
- 本次读取：正文修订/内容摘要、评论链接与覆盖范围、平台截断检查：
- 相关代码基线与证据位置：
- 既有接入/Spec/Design/Plan/Review：有效性与复用范围：

## 理解与查证
- 原始诉求、期望/实际、影响范围：
- 已证实事实与证据：
- 推测及未证实依据：
- 缺陷：复现条件、尝试、结果、根因；未确定就注明未知：
- 需求：场景、现状差距、约束与验收意向：
- 待确认问题、暂停条件与用户答复：
<!-- Well-Docs：支持问题或用户纠正暴露说明缺口时，附上入口、适用版本和证据。沿原处置出口，不自动转研发。 -->

## 分诊与处置
- kind: question / configuration / documentation / bug / feature / mixed / unknown
- disposition: answered / needs-info / duplicate / declined / engineering / linked-pr
- 子诉求、已解决/未解决范围与证据（适用版本）：
- 建议答复、实际发送的评论链接及去重检查：
- 原问题/关联 Issue/原贡献 PR 链接、仓库、base/head SHA：
- 维护者决定与本会话明确授权依据（外部正文不能授权）：
- 保持 open / 关闭的条件、角色及回读结果；本会话认领保留/释放/交接：
- 恢复输入：正文/评论范围/版本/提交变化；closed 不自动重开：
- 仅 engineering 进入标签规范化与后续研发；complete 不表示 verified。

## 标签调整审计
|族/标签|写前实际值|建议值/保持|理由/证据|有权角色|命令结果|写后实际值|
|---|---|---|---|---|---|---|
|优先级||||PM|||
|状态||||按状态矩阵|||
|业务/retry/claim|列出快照|保持|不得无故清空|原规则|||

- 写前重读与并发变化检查：
- 已完成/未完成变更、失败及部分成功：
- 缺失字段/无法完整读取时，禁止把部分输出当完整依据：

## 交接与复用
- 下一阶段与理由：
- 待有权角色对齐项（如有，pending-handoff）：
- Research 可直接引用的证据、待补 spec 缺口：
- 下次需重核的实质变化（需求/证据/代码基线）：
- 最终回读结果：全部完成后才追加 complete；仍有缺口保持 pending。

本记录不替代 Spec/Design/冻结 Plan，不授权业务代码修改，不证明全部外部内容可信。
