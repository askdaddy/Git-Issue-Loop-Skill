# 运行时输出与阶段摘要

本协议是 iloop 的可选观测层，服务于诊断与交接可读性。它不改变角色权限、远端写入语义或产品验收判定；Issue 仍是唯一事实来源。默认不建本地事件日志。判定与交接统一见 SKILL.md §2.1，反馈流程见 `references/feedback-loop.md`。

观测层分两部分：**脚本运行事件**（机器可读，opt-in）与**阶段摘要**（对话与 Issue 评论，人可读）。二者都是观测结果，不等于阶段完成或验收 PASS。

## 版本和标准入口

| 调用路径 | 采集开启时 | 关联范围 |
|---|---|---|
| v0.6.24 或当前直接调用 `git-ops.sh`，无 `ILOOP_CONTEXT` | `iloop.runtime.v1`，字段集见 A | 默认单进程，可传合法 `ILOOP_RUN_ID`。旧数据缺失的字段为 unknown |
| 当前源码 `run.sh` 或继承其任务上下文的 `git-ops.sh` | `iloop.runtime.v2`，保留 A 的公共字段，扩展见下表 | 本轮。采集关闭也能渲染同号摘要。一次调用只发一种版本 |

按[中文入口](../README_CN.md#复核一次运行)启动。宿主为每轮执行一次 `bash scripts/run.sh start 42`，将输出作为单个参数绑定到 `bash scripts/run.sh --context "$ctx"`，每次工具调用都复用这个前缀。新 shell 无须继承旧 shell 的 export。也可一次启动 `bash scripts/run.sh start 42 -- bash workflow.sh`，任务内直接执行 `git-ops.sh`。将句柄作为整体保存在任务内存中，不拆改字段，不用作权限凭证。切换任务或仓库时丢弃原绑定，并清除旧的显式覆盖。相同工单并行也要分别启动。

`start` 在没有覆盖时生成随机编号，支持合法的显式 `ILOOP_RUN_ID`。非法覆盖、随机源故障、丢失或损坏的上下文不补造关联。工单不符时事件不沿用旧号。角色切换沿用本轮，暂停记录原节点。严格核对后执行 `bash scripts/run.sh resume 42 "$prior"`，以返回值替换绑定，节点从 1 重新编号。证据缺失或冲突用 `unknown` 代替旧句柄，不能套用其他同票会话。编号未知时仅保留本地说明，不用作有效键。

含 #122 的源码在 Git 中默认生成 `v3:ISSUE:RUN:PREV:REPO` 句柄。REPO 由本地 Git 公共目录与 origin 地址计算。同一克隆下的 worktree 可共用此校验值，另一克隆、目录迁移或 origin 变更可能使句柄失效。跨仓误传时不沿用原运行号，恢复也不引用它。显式覆盖启动编号、非 Git 或无法生成绑定时保留旧 v2 语义。旧句柄可读，无法追证历史仓库。同仓同票的并行任务还需要独立的预期绑定。句柄版本不改变事件版本。

<a id="host-dispatch"></a>
### 宿主接入与停用

使用含 #122 的版本时，宿主可按[中文示例](../README_CN.md#核对宿主派发)或[英文示例](../README.md#check-host-dispatch)主动登记。工作目录保持目标 Git 仓库，命令路径以 Skill 根为准。普通入口不创建任务目录。

1. 在仓库外选仅宿主可访问的父目录。为已知票号的每个任务指定尚不存在的独立子目录，用 `ctx=$(bash scripts/host.sh start "$dir" 42)` 启动一次。进入新 shell、切换角色或暂停时，宿主把该任务的绝对目录和完整句柄作为两个独立参数传递。不要从票号或最近记录寻找另一份绑定。
2. 业务调用格式为 `bash scripts/host.sh call "$dir" "$ctx" [--capture] ENTRY --role ROLE …`，替换 ENTRY 和实际角色。常规用 `standard` 经 `run.sh` 发 v2。接入现有直调时，`inherited` 为带上下文的 `git-ops.sh`，也发 v2，`direct` 为无上下文直调，发 v1。建议显式传 `guard` 的票号，避免 v1 终态缺票号。每次只选一种入口，禁止为比较而重发业务写入。
3. 启动前登记序号、预期绑定和采集意图。省略 `--capture` 仍登记派发，加入该参数才由宿主独占本次 fd 3。业务标准流和退出码沿用原命令。对话渲染仍用 `bash scripts/run.sh --context "$ctx" render NODE BODY`，不计为业务调用。认领回执仍走[私有 fd 4](#claim-receipts)。缺事件时先核对是否支持该动作及本次捕获状态，不能由空输出推断业务结果。
4. 核实挂起记录、远端、认领和范围后，以 `next=$(bash scripts/host.sh resume "$dir" 42 "$ctx")` 恢复。仅成功时以 `ctx=$next` 替换绑定，节点从 1 开始，保留原目录及前序。若错仓、错票、错任务、旧句柄或目录冲突，暂停核对原始配对。无法恢复时保留现场，新任务另建目录，不拼接历史、不重放。
5. 含 #131 的版本为新任务在派发锁内另记总数，包含停采、未支持及未知动作。需要核对整次任务时，待所有调用结束，用当前句柄执行 `bash scripts/host.sh seal "$dir" "$ctx"`，把标准输出单独存入新的私有文件。收尾成功后只能再次读取同一收尾记录和快照，不能再 `call` 或 `resume`。暂停或换角色时不要收尾。
6. 用 `bash scripts/host.sh snapshot "$dir"` 导出跨运行的[脱敏快照](window-metrics.md#host-report)。快照和收尾记录都只输出受限字段，不含原始流、参数正文、身份、凭据、路径、仓库校验值或认领回执。不会自动上传。按[整任务核对与清理](window-metrics.md#host-seal)私下保管及复算。停用登记时移除宿主前缀，保持 `ILOOP_EVENTS_FD` 未设置。此后未登记的调用不计入报告。

**收尾失败时**　检查当前目录和句柄是否配对，是否仍有在途调用、缺少结束记录或计数不符。在途调用结束后可重新取收尾记录。中断且有结束记录的调用也占一槽。旧任务可继续调用和恢复，不能追补独立总数。无法核实时保留现场，仅查看局部快照，勿从表头抄录总数或重发业务命令。

**可选的单调计时**　含 #124 的宿主仅在 `--capture --timing` 同时出现时取样。先探测 PATH 中的 python3 或 python，跳过 WindowsApps 启动别名。所选解释器需为 Python 3.10+ 且系统提供不可调、分辨率不粗于 1 ms 的单调时钟。缺少能力时保留原命令与终态，不自动安装。只执行一次业务调用，不为补测重放写操作。

在独立序号登记和解锁后、启动子进程前取首样。等待业务进程和采集管道退出后取末样。两次用同一解释器调用系统 `monotonic_ns`，仅传固定探针，关闭输入和 fd 3、4、5。取微秒读数之差，整除 1000 输出毫秒。探针启动、调度、管道排空会引入额外时间。比较不同入口、采集模式、系统休眠行为或负载时要注明差异。宿主外层计时还包含登记、收尾等成本。

普通 `snapshot` 不导出计时。按[单次命令耗时](window-metrics.md#command-timing)显式导出扩展行。事件、审计和回执规则不变。UTC 继续定位窗口，单调读数不可跨进程运行区间拼接、用来排序或换算为日历时间。

### v2 终态

新增字符串字段 `previous_run_id`、`target`、`verification`、`observed`、`pr`、`node`，不适用或无证据均为 `unknown`。`verification` 取 `confirmed`、`mismatch` 或 `unknown`。`observed` 只含本次实际读取的白名单结果。下表中的判据均限于该次调用。保留 A 的四个动作及 #112 的失败分界。

| 动作 | 核验与 checkpoint |
|---|---|
| `issue.get.strict` | 含 #131 的版本仅对顶层 `issue get N --strict` 发一条 v2 终态。`read` 表示正文与评论命令均成功，`query-failed` 表示读取失败。事件不含内容，成功也不保证分页完整。内部读取不另发，普通读取、历史 `issue.get` 和 v1 直调不适用 |
| `issue.status` / `issue.priority` | target 为规范阶段、p0–p3 或 `none`。核验通过时 observed 与目标相同。实读不符报告可识别的单值、`none` 或 `conflict`。清理后添加失败与写后无法回读均不确认最终值 |
| `issue.claim.get` / `issue.claim.claim` / `issue.claim.release` | `observed` 与 `verification` 仅核对占用标签。重复认领 `already-claimed`，已无标签时释放为 `unchanged`。独立检查[审计和回执](#claim-receipts)，内部评论不另发事件 |
| `issue.retry.get` / `issue.retry.incr` / `issue.retry.reset` | 成功读取为 `read`，写后确认目标为 `incremented` 或 `cleared`。历史记录中的 `returned` 只能说明命令返回。见[重试核验与恢复](#retry-recovery) |
| `issue.close` / `issue.comment` / `integration.push` / `integration.pr-create` | 原始写入成功且回读相符才报 `verified`。写后异常见 `write-checked`。旧版 `returned` 仅说明调用成功。越权无写入，执行错误与角色拒绝分开 |
| `integration.pr-list` / `integration.pr-view` | `empty` 无输出，`rows` 有列表输出，`read` 详情有返回，`query-failed` 查询报错。`pr` 取查看参数，`issue` 仅取已绑定的明确关联，未知目标使用 `start unknown`。详情仍须按[集成契约](integration.md)核对编号、分支、SHA 和分页 |
| `issue.summary` | 正整数 `node`。`published` 发布已回读，`recovered` 写入报错但回读确认，`reused` 已有唯一同文。`lookup-uncertain` 查重不确定，`receipt-uncertain` 写后未确认，均停止。事件不含正文和评论地址 |

例如开发角色请求 `riper-review`，添加成功后读到空族，事件为 `partial / write-failed`，`target=riper-review`、`verification=mismatch`、`observed=none`。同样请求改成 `riper-blocked` 且回读失败，目标随之改变，后两项均为 `unknown`。开发角色关票则为 `denied / ROLE-001 / permission-denied / none`，无需调用平台。

<a id="write-recovery"></a>
### 写后核验与只读恢复

含 #121 的源码对关票、普通评论、认领、释放、推送和创建 PR 执行写后核验。关闭采集或 fd 3 故障时同样生效。v2 仅为这六个动作按顺序追加以下字段。

| 字段 | 含义 |
|---|---|
| `write_exit_code` | 主写入的原始 CLI 退出码，认领与释放为标签写入 |
| `audit_exit_code` | 内部审计评论写入的原码。两个原码均为数字，未调用、不可得或不适用时为 `"unknown"` |
| `audit_verification` | 独立回读审计评论的结果，与主操作 `verification` 同为 `confirmed`、`mismatch` 或 `unknown` |
| `claim_ref_state` | `available` 已私下交出引用，`withheld` 未能交接，`matched` 已核对原引用，其他为 `unknown`。不含引用值 |

`exit_code` 是包装器最终退出码。写入非零时保留原码，即便实际状态已符合也须暂停。原码 0 但不符或证据不足时退出非零。`confirmed` 仅证明当次读到目标状态，无法证明变更者。`mismatch` 有可信反证，`unknown` 缺可靠证据。不要从历史记录补造新字段。

| 情况 | 核对方式 |
|---|---|
| 关票 | gh、glab、tea 核对完整仓库路径、编号和状态。tea 先只读探测 `issues close` 或 `issue close`，写后不改语法重试。原码 0 但实读开放为 `open / mismatch`，最终码 1。原码 11 但实读已关为 `closed / confirmed`、`partial`，最终码 11 |
| 普通评论 | 要求同仓同票的规范 HTTPS 评论地址、可信 ID 和完整回读中的对应正文。gh、tea 识别 `#issuecomment-数字`，glab 识别 `#note_数字`。只见同文或缺少 ID 时不能确认。阶段摘要另按 `issue summary` 的唯一键及 `--recover` 恢复 |
| 认领或释放 | [分别核对标签、审计与私有引用](#claim-receipts)。仅有标签不能证明审计已落地 |
| 推送或创建 PR | [复查远端引用和 PR 证据](integration.md#delivery-checks)，禁止重推或再次创建 |

失败后只读核对。沿用原任务和角色执行 `issue get N --strict`，确认同仓同票、实际状态与评论。命令成功不保证分页完整，缺页、并发变化或归属有歧义即停。保留原结果和本次独立观察，证据齐全后仅补缺失交接，不补写、不回滚。不要把读回的正文、凭据或私有引用复制到诊断或事件。

### 重放与离线复核

`bash scripts/run.sh events < events.ndjson` 读取脚本原始单行 NDJSON。仅接收原始扁平格式，勿先重排字段或格式化。当前输入内相同有效 `event_id` 且逐字相同只输出一次，异文冲突或格式错退出非零，丢弃该批输出并排查。编号不同的调用分别保留，缺失或 `unknown` 逐行保留，不能据此判断唯一次数。不建统计库。

从仓库根目录执行 `bash test/iloop-runtime-v2-invariants.sh` 复核独立进程、并行任务、角色交接、暂停恢复、写失败、拒绝、摘要冲突和通道故障。四次调用应得 4 条、1 个 run、4 个事件编号，两轮并行为 8 / 2 / 8，四条追加一条副本后为 5 行、4 个动作。模拟 CLI 验证分支和轨迹，真实宿主绑定和线上写入需分别列证。

<a id="retry-recovery"></a>
## 重试核验与恢复

含 #120 的源码在关闭采集时仍执行相同保护。读写命令见[中文入口](../README_CN.md#核对-qa-重试计数)与[英文入口](../README.md#check-qa-retries)。直接调用未绑定的 v1 不发 retry 事件。旧版 v2 的 `verification=unknown` 不能补算为已确认。

### 先看请求结果，再核对远端

- `issue retry N get` 完整读取时返回数字 0–3。诊断包括多值 `conflict`、同值重复 `duplicate`、非法 `invalid` 或读取不全 `unknown`。出现这些异常时，检查点为对应的 `retry-*`，不返回计数、不写标签。写前起点变化时停在 `retry-changed`。
- 仅当旧版 glab 或 tea 明确不支持相应结构化选项时，单票回退到文本头部。要求 `--` 结束行之前恰有一个 `labels:` 或 `Labels:` 字段。字段为空可确认空族，含逗号则无法区分标签内的逗号与多个标签，按 `unknown` 停止。正文同名字段不参与判断。
- `permission-denied` 表示角色不符，`retry-limit` 表示已到上限，`reset-confirmation` 表示重置确认缺失或票号不符。均停止写入，不得通过换角色、重跑或清零绕过。
- 写入只有在命令成功且最终读到唯一目标值（重置时为空族）才报完成。非零时立即停止分发，保留原退出码。`target` 与 `observed` 中的计数都是字符串。`verification` 描述读回与目标的关系，无法单独证明写入者身份。不要将原始标签、报告正文或身份写进事件。

以初值 1、目标 2 的自增为例。

| 场景 | 退出码与检查点 | observed / verification | 下一步 |
|---|---|---|---|
| 写后唯一值为 2 | 0 · `incremented` | `2 / confirmed` | 关联原报告，退 Plan |
| 删除后旧标签仍在 | 非零 · `cleanup-mismatch` | `1 / mismatch` | 停止，不添加 |
| 清理成功，添加返回 0 但仍为空 | 非零 · `write-mismatch` | `0 / mismatch` | 保留已清理事实，停止 |
| 添加返回 0，最终读回失败 | 非零 · `readback-failed` | `unknown / unknown` | 保留清理证据，核实添加结果 |
| 添加已生效但回执丢失，CLI 返回 7 | 7 · `add-failed` | `2 / confirmed` | `partial`，停止，按下文核实本轮归属 |

重置目标为 `0`，原本已空无需删除，仍有残留不能报已清零。写命令报错时保留 `remove-failed` 或 `add-failed` 和原退出码，另看 `observed` 与 `verification`。例如删除报错但回读为空，结果为 `partial / label-cleanup-only`，即使重置目标已确认也暂停。

已确认清理后若添加回读失败或添加丢回执且实读为目标，保留 `partial`，`side_effects=unknown`。此时添加可能已生效，不能断言仅清理。若清理后只剩另一计数，停止在删除步骤，保留并发写入的值。跨请求没有事务保证，不补删、不回滚。

### 由 QA 按正式报告恢复

1. 发生已确认 FAIL 时，在[正式报告](../templates/verify-report.md)写明计划、审查 SHA、原 K 和预期动作。先发布并核对唯一正文与评论 ID，按仓库、工单和评论 ID 关联后续结果。缺页、缺 ID、同轮重复报告或内容矛盾均暂停。报告发布回执不明时只读核对，若用 `issue summary` 发布，沿用原摘要参数加 `--recover`，不换号重发。
2. 仅在确定为本轮首次登记且 K 小于 3 时，QA 用 `issue retry N incr --expect K`。该参数检查起点。单独调用 `incr` 仍可自增，但脚本无法识别是否属于同一份报告。多项 FAIL 共用一次登记。仅有无法验证项时不登记。
3. 恢复时先用 `issue get N --strict` 和 `issue retry N get` 核对原报告、交接、后续报告或重置、当前计数与归属。保留原调用记录，另记本次观察。只有证据唯一且一致、已证实本轮到达目标时才补缺失交接。交接齐全直接沿用。重复恢复不写计数。
4. 例如已写丢回执后读到 `2`，不能仅凭这个数字推断写入者。若存在后续重置、并发改动、原值仍在但请求发送不明、清理后中断或其他歧义，暂停并交人工核对。禁止重放自增或自动清零。本轮 `2→3` 仍退 Plan，新一轮从 3 开始仍 FAIL 才按上限转 blocked。

<a id="claim-receipts"></a>
## 认领回执与故障恢复

匿名认领始于 #114，以下交接与写后核验适用于含 #121 的源码。旧版评论可能包含个人信息，勿转抄或批量改写。新评论只记录本票、动作、UTC、安全分支表示、匿名认领号和写后标签观察。分支仅显示核实过的 `riper/本票编号`，无法确认时为 `unknown`。平台仍显示作者，脚本不采集个人身份。平台占用由 `riper-claimed` 判断。认领是尽力协调，跨机器读写仍可能竞态。

|标识|用途|生命周期|
|---|---|---|
|`run_id`|关联脚本事件和阶段摘要|恢复换号。一次运行可有多次认领|
|`c-` 开头的认领号|配对本票认领和释放评论|新认领新号，跨角色与暂停保持。随机源不可用时为未知，未知不能彼此配对|
|`claim_ref`|宿主本地核对原回执|认领后读取当前工单的完整可见记录。核实成功才给出引用。释放后丢弃，不作为权限或身份凭证|

操作见[中文](../README_CN.md#认领交接和释放)和[英文](../README.md#coordinate-a-claim) Bash 示例。宿主须显式设置 `ILOOP_CLAIM_FD=4` 并给 fd 4 打开专用私有管道。不得指向终端、常规输出、诊断或事件通道。仅读取一行原始引用，停止匹配旧输出前缀。禁用命令跟踪，禁止打印、全局导出或写入仓库。授权释放时仅通过本次调用的 `ILOOP_CLAIM_REF` 传递原引用。它关联仓库、工单、匿名号、原评论 ID 和正文。校验值由 Git 本地计算，不写入对象库，不进入事件或评论。变更 remote、编辑认领记录或遗失引用都可能需要人工核对。禁止从公开评论重新构造回执。

完整读回要求有可靠计数、独立正文和不重复的数字评论 ID。按 ID 核对未释放记录，存在冲突、已有更新释放或读不全时不猜。gh/glab 复用摘要的评论投影。tea 普通评论与审计单独读取详情 index、url、comments 总数与 comments list 的 id、body。仅在结构化字段齐备、页内记录数与总数匹配时配对。当前单页请求上限为 100，实际字段或分页能力不足时引用为未知。此处不扩展 tea 的自动摘要发布能力。

|现象|如何处置|
|---|---|
|重复认领或他人持有|跳过，交人工确认，禁止抢占。未认领的释放不写入|
|未接好私有通道或交接失败|即使标签和审计均已确认，`receipt-withheld` 仍为 `partial`，退出 1，须停止。保留认领现场，勿再写一次获取回执|
|缺失、失效或冲突的引用，或审计缺页|已认领时在移除前以 `association-unknown` 停止，交人工核对。旧有效 v1 引用仍可校验，遗失时不能无引用自动释放|
|标签写入失败、实读不符或未知|认领添加失败 `add-failed` 时不发评论。其余情况保留标签和审计各自原码。标签两次回读需一致且符合目标，`claim-uncertain` 或 `removal-uncertain` 均须停下核对|
|审计拒绝或丢回执|`audit-failed` 表示评论调用非零，`audit-uncertain` 表示调用成功但未能证实。核对同票、动作、匿名号与实际记录。完整快照证实缺失为 `mismatch`，已写丢回执可为 `confirmed`，不完整保留 `unknown`。不得补发、回滚或重新认领|

写入两步都失败时，最终码保留标签的原码。`matched` 只说明移除前已关联原认领，释放评论仍须独立核验。当前 `audited` 要求两次写入与核验均成功，认领已交接或释放已匹配。历史同名检查点不能证明引用可用。旧 v1 不增加事件。离线复核按[本地维护检查](../docs/README.md#本地维护检查)禁用真实写入，运行认领及 v2 回归，分别检查模拟 CLI 载荷、落地正文、失败诊断及事件。三端真实写入须另行授权。

## A. 结构化运行事件（iloop.runtime.v1）

### 启用与通道

默认完全关闭。调用者需要同时做两件事：

```bash
exec 3>events.ndjson
ILOOP_EVENTS_FD=3 ./scripts/git-ops.sh --role developer issue status 42 riper-execute
```

- 只有 `ILOOP_EVENTS_FD=3` **且** 调用者预先打开 fd3 时才启用；其他值或未打开 fd3 时不产生任何事件，也不报错。
- 事件只写 fd3，每行一个 JSON 对象（NDJSON）。不写日志文件、不联网、不实现指标后端、不自动上报。
- 一个进程最多产生一条「完成事件」，在进程退出时写出；不做事务性追踪。
- 未指定的字段一律为 `unknown`，禁止猜测或从自由文本推断。

### 首版覆盖范围（冻结）

| `action` | 命令 | 说明 |
|---|---|---|
| `issue.priority` | `issue priority <N> <p0..p3>` | 参数合法、进入该命令路径即纳入 |
| `issue.status` | `issue status <N> <riper-*>` | 同上 |
| `issue.comment` | `issue comment <N> <body>` | 仅顶层命令；claim 等内部审计评论不额外产生事件 |
| `guard` | `guard <role> [N]` | 不发起远端写入 |

其他命令（`issue list/get/create/close/reopen/label/retry/claim`、`labels init`、`workspace *`、`platform`、`doctor`、`integration *`）首版**不覆盖**，不产生事件。未覆盖命令也不代表其行为不可观测，只是本契约不作机器可读承诺。事件同样不覆盖 Agent 的思考、工具选择或其他宿主行为。

### 包络字段

| 字段 | 类型 | 取值 |
|---|---|---|
| `schema` | string | 固定 `iloop.runtime.v1` |
| `run_id` | string | `r-` + 32 位小写十六进制；无法确认时 `unknown` |
| `event_id` | string | `e-` + 32 位小写十六进制；无法确认时 `unknown` |
| `time` | string | UTC `YYYY-MM-DDTHH:MM:SSZ`；无法确认时 `unknown` |
| `skill_tag` | string | 稳定 tag `vX.Y.Z`；非 git 安装或无法确认时 `unknown` |
| `skill_sha` | string | 40–64 位小写十六进制；无法确认时 `unknown` |
| `issue` | string | 正整数 Issue 编号；不适用或无法确认时 `unknown` |
| `role` | string | `planner` / `developer` / `reviewer`；未显式指定或非法时 `unknown` |
| `action` | string | 上表四个动作之一 |
| `result` | string | `success` / `denied` / `failed` / `partial` |
| `rule` | string | `ROLE-001` / `WORKSPACE-001` / `unknown` |
| `exit_code` | number | 进程原始退出码；无法确认时字符串 `"unknown"` |
| `duration_ms` | number | 秒级时钟折算（精度 1000ms）；无法确认时字符串 `"unknown"` |
| `checkpoint` | string | 固定枚举，见下 |
| `side_effects` | string | `none` / `unknown` / `label-cleanup-only` / `remote-write` |

`checkpoint` 可取 `verified`、`write-checked`（含 #121 的普通评论）及以下既有值。`requested`、`permission-denied`、`family-cleaned`、`family-cleanup-failed`、`add-failed`、`write-failed`、`branch-mismatch`、`violations`、`clean`、`completed`。

### result 语义

| `result` | 含义 |
|---|---|
| `success` | 受覆盖操作返回成功。**不表示**阶段完成、验收 PASS 或后续步骤已执行 |
| `denied` | 在任何远端写入前被角色权限拒绝（`ROLE-001`） |
| `failed` | 受覆盖操作失败；副作用见 `side_effects` |
| `partial` | 有证据确认部分步骤完成，整体未完成或未获确认。显式 none 清空仍按已有删除成功后再失败判定，首次删除失败不称部分完成 |

### side_effects 语义

| 值 | 含义 |
|---|---|
| `none` | 未发生远端写入（权限拒绝、guard、只读路径） |
| `unknown` | 可能已发生远端写入，但当前证据不能确认；不得声称「没有写入」 |
| `label-cleanup-only` | priority/status 仅确认同族清理步骤完成，添加调用失败。不能据此断定目标没有写入 |
| `remote-write` | 远端写调用成功或已观察到目标状态。分别核对原码和实读结果 |

<a id="label-results"></a>
### 普通阶段和优先级设置的结果

适用于 v0.6.24 之后包含 #112 的实现。旧版的 `completed` 可能仅代表添加调用成功。下表沿用 v1 字段，显式 `none` 清空不走添加流程。

| 实际证据 | result | checkpoint | side_effects |
|---|---|---|---|
| 添加前仍有冲突或读不可信，无法证实局部变化 | `failed` | `family-cleanup-failed` | `unknown` |
| 补删前后快照证实部分变体消失，仍有冲突 | `partial` | `family-cleanup-failed` | `unknown` |
| 清理检查通过，添加调用非零 | `partial` | `add-failed` | `label-cleanup-only` |
| 添加返回 0，目标缺失、冲突重现或写后读取失败 | `partial` | `write-failed` | `unknown` |
| 添加成功且最终快照中同族仅有规范目标 | `success` | `completed` | `remote-write` |

删除返回 0 也可能只是旧值原本不存在。添加前核验防止追加冲突目标，写后核验捕获未生效和并发变化。清理通过只证明当时没有冲突。写后实读不符与无法读取由 stderr 区分，`unknown` 表示写入影响无法完全确定。失败均非零退出，添加报错保留原退出码。停止分发并按[操作说明](../SKILL.md#标签写入的目标检查与显式修复)严格回读后再决定。

### run_id、event_id 与跨进程关联

- `run_id` 与 `event_id` 均来自 128-bit 随机值；`event_id` 在同一 run 内唯一，跨进程不做去重。
- 调用者显式传入 `ILOOP_RUN_ID` 可把多个进程关联到同一次运行；必须匹配 `r-[0-9a-f]{32}`。不合法的值输出 `unknown`，**不回显**原值，也不会被替换成新 ID。
- 未传入时每个进程各自生成 `run_id`；需要关联时由调用者显式传递，不依赖环境继承之外的自发机制。
- 恢复（resume）开启新的 `run_id`，并在阶段摘要中记录前序 `run_id`；不把恢复伪装成同一次运行。

### 失败隔离与脱敏

- 事件写入失败、fd3 关闭或读端断开都不改变原始 stdout、stderr 与退出码，不重放远端调用，不覆盖原始错误。
- 默认只输出固定枚举、校验后的数字与 ID、Skill tag/SHA。绝不采集命令参数正文、Issue 正文、日志、环境变量、凭据、源码、绝对路径、私有 URL 或完整对话。
- 未知角色保留 `role: unknown`（无法归因），不等于已确认违规。

### 已知限制

- 无事务语义：事件只描述「这次受覆盖调用返回了什么」，不保证多步操作的原子性。
- 秒级时钟：`duration_ms` 精度为 1000ms。
- 进程被 SIGKILL 或宿主强杀时，EXIT trap 不执行，可能没有完成事件。
- 不是审计日志，不能替代 Issue 评论、反馈流程或 QA 验收；事件与重放本身不提供跨运行统计与看板。含 #115 的源码可另用[窗口统计](window-metrics.md)对独立证据做离线复算。

## B. 阶段摘要

### 五类节点

| 节点 | 触发时机 | 主要去向 |
|---|---|---|
| `boot-dispatch` | 会话启动、doctor 之后、分发决定角色与阶段时 | 对话 |
| `stage-handoff` | 角色/阶段交接（研究→创新、计划→执行、执行→审查等） | 对话；已有业务 Issue 时按批次写回 |
| `pause` | 等待用户答复、环境/权限缺失、计划缺陷、QA FAIL、认领冲突 | 对话；必要时写回 Issue |
| `resume` | 从暂停、blocked 或重试中恢复 | 对话；写回时关联前序 `run_id` |
| `close` | 验收通过、交付完成、转 blocked 或本轮终止 | 对话；Issue 评论按闭环规则 |

摘要必须说明：当前阶段与角色、进入依据、已完成项、未完成项、下一步，以及等待原因（若有）。未到达的节点不得伪报完成。

### 证据分层

每一条结论都要标明来源：

- `[script-observed]`：来自本次运行事件或 `git-ops.sh` 明确输出（如标签、退出码、事件字段）。
- `[agent-declared]`：Agent 的判断或声明，尚未被脚本或测试证实。
- `[unverified]`：缺少环境、权限或证据，保持未知。

脚本操作成功只能记作 `[script-observed] success`，不得据此宣称阶段完成或产品验收 PASS；QA 的 PASS 只能来自独立验收。

摘要关联 `run_id` 与节点序号；恢复时同时记录前序 `run_id`。

### 写回规则

按任务递增分配节点。把[模板](../templates/run-summary.md)首行以下的标题与正文传给绑定入口 `render 2 "$body"` 或 `--role developer issue summary 42 2 "$body"`。入口补首行。恢复首节点有前序证据时自动附上 `previous_run_id`。同一键重核必须使用原绑定、节点和原文。

写前从当前仓库的指定 Issue 读取独立评论，校验编号、可见总数和稳定 ID。gh 比较详情总数和结构化评论，glab 要求可见 notes 与用户评论总数对应。缺字段、超过可见页、格式不兼容或 tea 缺少已核实的无损投影时暂停，不以人读表格冒充完整快照。该限制仅针对自动摘要，普通业务评论权限不变。工单正文不参与匹配。独立标记可在首行、标题后或末尾。排除围栏代码、缩进、引用、模板占位和非法值。只统一 CRLF，忽略标记本身和外围空行，保留正文内部差异。

首次未命中才写一次，随后即使写调用报错也回读。唯一同键同文打印实际 `comment_id`。异文、多条或不确定时停止，原命令追加 `--recover` 只读，不自动重发。并发读写没有事务保证。该流程与 fd 3 开关无关。


- 对话摘要：每次启动、交接、暂停、恢复、结束时都给出。
- Issue 评论：仅针对**已存在且已获授权**的业务 Issue，在关键节点或合理批次写回；不逐命令刷屏。
- 不写评论的场景：help、只读候选列表、Issue 尚未创建、目标未确认、只读审计。观测需求不额外建票。
- 去重标记：评论首行使用 `<!-- iloop-summary run_id=<run_id> node=<n> -->`。重试前先严格读取 Issue 确认该标记是否存在；写回后回读评论 URL/ID 作为成功依据。
- 写回失败或部分完成须如实报告，不盲目重试；不得声称已写回。
- 不复制 spec/design/plan 全文，不建本地双写；远程 Issue 不可用时沿用既有 fallback 与「缺 CLI/授权即停止」规则。
- 不引入本地事件日志、遥测后端、指标系统或自动修正标签/阶段的能力。

### 事件与摘要的关系

事件是脚本侧的机器事实；摘要是 Agent 侧的组织与解释。摘要可以引用事件的 `run_id`、`result`、`rule`、`checkpoint`，但不得把 `success` 扩写成「阶段已完成」，也不得把 `unknown` 补成确定结论。

## 示例

事件（单行 NDJSON，写入 fd3）：

```json
{"schema":"iloop.runtime.v1","run_id":"r-0123456789abcdef0123456789abcdef","event_id":"e-fedcba9876543210fedcba9876543210","time":"2026-10-22T06:00:00Z","skill_tag":"v0.6.11","skill_sha":"178b0fb61a4c253c861cdf90b446255a018641b7","issue":"42","role":"developer","action":"issue.status","result":"success","rule":"unknown","exit_code":0,"duration_ms":0,"checkpoint":"completed","side_effects":"remote-write"}
```

阶段摘要（Issue 评论）：

```markdown
<!-- iloop-summary run_id=r-0123456789abcdef0123456789abcdef node=2 -->
# 阶段摘要

- 节点: stage-handoff
- 当前阶段 / 角色: [E] 执行 → [R] 审查 / 开发 → QA
- 进入依据: [script-observed] 状态标签已切到 `riper-review`；[agent-declared] 计划步骤 1–2 已完成
- 已完成: 事件契约实现与文档；既有 19 组不变量测试通过
- 未完成: [unverified] QA 黑盒验收尚未执行
- 等待原因: 无
- 下一步: QA 按冻结 plan 第 3 步验收
- 证据: 事件 run_id（见上）与提交 SHA
```

<a id="host-results"></a>
## 宿主结果与安全恢复

含 #130 的源码在 `host.sh call` 显式启用 `--capture` 后，对支持的 v2 命令在宿主私有目录分别保留业务进程退出码和经核验的事件字段。不开启采集时不生成这些记录。沿用已有调度与终态版本。事件投影不含原始流、参数、正文、身份、路径、凭据或私有引用。文件写入故障不改变主命令退出码，私有交接仍独占 fd 4。仅导出受限字段，保留任务目录与快照时须继续私下保管。

普通 `snapshot` 不导出结果。显式添加 `--results` 后用 [host-report 逐槽核对](window-metrics.md#command-results)。进程码来自宿主，事件 `exit_code` 由包装器报告，`write_exit_code` 和 `audit_exit_code` 分别来自实际写入与审计操作。最终码与原写入码可能不同。缺失字段不能从其他码反推。投影是受限观察，不认证写入者，也不授予后续操作权限。

- 遇到 `partial`、`mismatch`、`unknown` 或两端退出码矛盾，先查同槽来源，再按[写后恢复](#write-recovery)只读核对。普通评论即便同文存在，缺乏唯一身份仍不能确认。
- 对认领与释放分别看标签、审计和[回执状态](#claim-receipts)。`available` 仅说明当时交出，不能证明现在仍持有。遇到 `withheld` 保留现场并人工核对。禁止从导出恢复私有引用或据此自动释放。
