# Git Issue Loop Skill

[English](README.md)

当前稳定版：[v0.6.24](https://github.com/askdaddy/Git-Issue-Loop-Skill/releases/tag/v0.6.24)。版本变更见 [CHANGELOG.md](CHANGELOG.md)。

`iloop` 是一个面向 Agent 的 Issue 驱动 RIPER 研发闭环 Skill：
**目标登记（Goal）→ 研究（Research）→ 创新（Innovation）→ 计划（Plan）→ 执行（Execute）→ 审查（Review）**。
给一句目标也可以：Planner 会先把目标整理成草稿、经你确认后登记为 Issue，再进入闭环（目标直入）。
Git Issue 的正文、评论和标签是流程状态的唯一事实来源。阶段文档（`docs/issues/<N>/`）仅在远程 Issue 不可用时作为降级 fallback，不做双写冗余。

Skill 通过官方 CLI 支持 GitHub、GitLab、Gitea 和 Forgejo：分别是 `gh`、`glab`、`tea`。

## 及时对齐项目文档

每轮研究时，PM 对照实际行为检查相关说明，在计划中明确读者需要了解的变化和验证方法。开发随实现更新 README、使用指南或示例。QA 交付前核对最终差异和验证证据。迭代收尾再按累计变更复查，避免多张票各自正确、合起来互相矛盾。

例如，命令默认值改变时，同步使用示例和配置说明，核对帮助输出。内部重构未影响读者时，在 Issue 说明核对依据即可。项目文档与阶段记录分开维护，路径权限见 [SKILL.md §0.1](SKILL.md#01-及时对齐项目文档)。

### Well-Docs 主动维护

[Well-Docs](references/well-docs.md) 是继 Issue Driven、SDD、Lazy Ladder 之后的第四项核心工程理念。使用者无需专门提醒。遇到用户纠正、排障取得新证据、QA 返工或多张票影响同一模块时，iloop 会核对现有说明能否让读者独立完成任务。

例如，贡献者按指南运行测试却触发真实写入。若计划已覆盖安全运行本地测试，开发可以直接修正命令、补充原因和预期结果。QA 从文档入口验证。跨模块重写另行规划。没有读者影响时，只在 Issue 留下核对依据。

### 按需盘点文档

从 v0.6.23 起，打开目标仓库，向 Agent 输入 `/iloop docs` 即可[只读盘点项目文档](references/docs-audit.md)。也可以用 `/iloop docs audit docs/deploy/` 限定目录。报告列明覆盖范围，并逐项给出出处、读者影响、置信理由和修复建议。本地盘点可离线完成，无需平台 CLI。

输入 `/iloop docs align D1` 可预览发现 D1 的修复方案。盘点和预览都不改文件或 Issue。实际修复需要明确授权，并沿用现有 Issue、计划和验收流程。

## 提供的能力

- `/iloop` 入口，可执行完整 RIPER 闭环、仅计划、验收、环境自检，或 `help`（输出用法速览 + 本地已安装版本）。
- 会话粘性 buffer：一次有效调用后，提问、等待确认或报告阻塞都只是**挂起**而非退出；用户回复即回到同一 Issue、阶段、角色与执行范围继续。只有 `/iloop exit` / `退出 iloop` 等显性指令或新会话才离开；退出默认保留认领，不自动改 Issue 状态。
- Issue 正文来源标记：经 `git-ops.sh issue create` 创建的 Issue 自动追加可见页脚，包含 Skill 仓库 URL、版本、短 SHA、角色、入口与 UTC 时间；它是来源说明而非身份认证，缺失不改变接入、阶段保护或权限判定。
- 裸 `/iloop` 自动挑选：只读扫描 open Issue，按 `p0`→`p3`、同优先级编号升序排序，跳过阻塞、[重试达上限或计数异常](#核对-qa-重试计数)、已验收未关闭及已认领的工单，呈报候选清单、选择理由与跳过项；**等用户确认后**才加载角色，且每次调用只处理 1 个 Issue。
- 启动分发：编号入口先判断接入需要，再按 RIPER 状态与阶段产物续跑。外部或来源未知的报告先由 Planner 查证、最小修正标签，保留合法进度。
- 启动时对照官方仓库最高稳定 tag 检查 Skill 是否有更新；有则询问是否升级，不自动切换。
- 目标直入：给 `/iloop` 一句目标而非 Issue 编号，Planner 会整理草稿、经确认后创建 Issue 并设优先级，再经分发进入闭环（新建 Issue 会落入研究）。
- 严格角色分工：Planner 负责规范和计划，Developer 按已批准计划实施，Reviewer 进行黑盒验收。
- 规格驱动交付：计划是冻结契约；任何计划变更都必须显式退回计划阶段。
- 十种[阶段思考方法](references/thinking-methods.md)：默认按任务和阶段自动选择，也可显式点名或组合使用，结论融入现有阶段产物；方法选择不扩张角色权限、任务范围或冻结验收。
- 最少代码梯子（`references/lazy-ladder.md`）约束 HOW：在验收范围内取最短 diff；合法改道须留一行 `skipped:` 评论。
- 三个互斥的 Issue 标签族——优先级（`p0`–`p3`）、RIPER 状态、重试计数（`riper-retry-1`–`3`）——外加一个受管非排他的认领标签（`riper-claimed`，标记 Issue 已被某会话认领，使并行会话的自动挑选跳过它），合计 15 个内置标签，由 `labels init` 幂等创建；它还会安全迁移仓库级 `P0` 等历史大小写变体所关联的 open/closed Issue，验证成功后再删除变体，失败时保留变体并停止。
- T0 硬边界：Planner 与 Reviewer 禁改业务代码；提交前 `guard <role>` 会用 `git status` 比对角色可写区域，越界即 `exit 1`。
- `scripts/git-ops.sh` 根据 `git remote` 自动识别平台、调用官方 CLI、按角色硬性校验 Issue 操作权限，且拒绝改走 REST API 或代填凭据。
- 面向并行会话的按 Issue 工作区隔离：只有分支不等于隔离——共用一个克隆的会话共享同一个 HEAD 与 index 锁。因此 `workspace start <N>` 会在**仓库外** `../.iloop-worktrees/<repo>/<N>` 建一个真正的 `git worktree`，挂上 `riper/<N>` 分支，基分支恒为 `origin/<默认分支>` 而**不是本地分支**，所以不会继承别的会话尚未推送的提交。`workspace status` 只读报告你在哪个工作树、哪条分支、归属哪个 Issue；`workspace finish <N>` 仅在工作区干净且已合并进上游时才清理，否则拒绝而不是丢弃任何一方；`guard <role> <N>` 会额外校验当前分支是否就是 `riper/<N>`。
- [Chrome 调试 Profile](references/browser-profile.md)（自 v0.6.24 起）。宿主支持时，按 Agent 工具跨项目、跨会话复用专属 Profile。需要干净起点或并发冲突时按需隔离，宿主无法确认的状态须说明。该规范不改全局配置。
- 离线纠错反馈：全局队列放在 Skill 安装目录之外，跨会话保留问题；闭环终点或 buffer 挂起/退出时，待上报队列非空才询问，逐条授权后上报。角色操作被拒绝、工作区越界或证据缺失时，仍先纠偏并使用既有有限字段草稿。
- 可选的结构化运行输出：`issue priority`、`issue status`、`issue comment`、`guard` 可在调用者预先打开的 fd3 上输出一条 NDJSON 事件（`ILOOP_EVENTS_FD=3`）；并提供区分「脚本观察事实 / Agent 声明 / 未验证」的阶段摘要模板（`templates/run-summary.md`）。默认关闭：不写本地事件日志、不联网，不改变 stdout、stderr 与退出码。契约见[运行时输出](references/runtime-output.md)。
- QA 通过核验后的 PR 交付，合并与发布另需授权；PR base 默认仓库默认分支，可用 `--base <branch>` 指定非默认集成分支。仅本地交付时 Issue 保持 open。
- `test/` 下 shell 不变量测试，覆盖 stub CLI 行为与契约检查；第三方接入场景走查属于协议审阅，不等同于独立 Agent 端到端测试。此处不写具体数量：数字会在 `test/` 变化时立刻过期，且两个并行分支各加一组时会静默合并成错误数量（#86）。

## 复核一次运行

在干净的 `riper/42` 工作区用 Bash 跑下面的只读示例。在其他项目请用 Skill 绝对路径。每个任务由宿主启动一次，独立 shell 由宿主统一绑定命令前缀。使用脚本编排时可用 `bash scripts/run.sh start 42 -- bash workflow.sh` 让全部子进程自动继承。角色交接保留绑定，并行任务各自启动。

```bash
ctx=$(bash scripts/run.sh start 42)
task() { bash scripts/run.sh --context "$ctx" "$@"; }
(
  export ILOOP_EVENTS_FD=3
  task --role developer guard developer 42
  task --role developer guard developer 42
) 3> >(bash scripts/run.sh events >&2)
task render 1 '# Pause'
ctx=$(bash scripts/run.sh resume 42 "$ctx")
task render 1 '# Resume'
```

仅子 shell 打开 fd 3 和开关。应看到两条 v2 事件，共用一个运行编号，事件编号不同，暂停摘要与事件同号。退出子 shell 即停止采集。恢复后换号并引用前序。实际恢复先以 `issue get 42 --strict` 核对挂起目标和认领，前序无证据时传 `unknown`。直接调用未绑定的 `git-ops.sh` 仍为 v1，默认各自生成编号。

获准后用 `task --role developer issue summary 42 2 "$body"` 发布摘要，只传标题和正文。回执不明时用相同参数加 `--recover` 只读核对，冲突或读取不全时停止。平台限制与离线复测见[事件与摘要契约](references/runtime-output.md)。

## 核对宿主派发

含 #122 的源码可在仓库外的私有目录登记派发。下例用 Bash 在干净的 `riper/42` 分支做四次本地检查，任务目录保留在临时存储中，不访问平台。在其他项目请用 Skill 脚本绝对路径。

```bash
(
  set -euo pipefail
  unset ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_EVENTS_FD
  private=$(mktemp -d "${TMPDIR:-/tmp}/iloop.XXXXXXXX")
  dir="$private/task"
  from=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ctx=$(bash scripts/host.sh start "$dir" 42)
  bash scripts/host.sh call "$dir" "$ctx" --capture standard --role developer guard developer 42
  bash scripts/host.sh call "$dir" "$ctx" --capture inherited --role reviewer guard reviewer 42
  bash scripts/host.sh call "$dir" "$ctx" --capture direct --role reviewer guard reviewer 42
  ctx=$(bash scripts/host.sh resume "$dir" 42 "$ctx")
  bash scripts/host.sh call "$dir" "$ctx" standard --role reviewer guard reviewer 42
  sleep 1
  to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  bash scripts/host.sh snapshot "$dir" |
    bash scripts/metrics.sh host-report "$from" "$to" "$to"
)
```

预期标准入口 `entry 2/4`、采集启用 `enabled 3/4`、终态送达 `delivery 3/3`、正确归属 `attribution 2/2`。只有 `standard` 经过 `run.sh`，继承上下文的直调也会发 v2。v1 直调排除在归属分母外。恢复后换号，末次省略 `--capture` 仍登记派发。等待一秒让末次调用落在右开窗口内。

换 shell 或角色时保留目录与当前句柄。真实恢复先核对挂起点，并行任务各用独立目录。停用登记时退回上文普通入口并关闭采集。结果仅限已接入任务。详见[接入与排障](references/runtime-output.md#host-dispatch)和[快照与分母](references/window-metrics.md#host-report)。

含 #124 的版本可将示例中的 `--capture` 换成 `--capture --timing`，并用 `snapshot "$dir" --timing` 查看[单次命令耗时](references/window-metrics.md#command-timing)。可选探针使用已有的 Python 3.10+ 单调时钟，包含启动和采集开销。缺测保留未知。给旧读取器导出时省略快照的计时选项。

### 核对整次任务

含 #131 的版本可为新任务独立保存最终派发总数。从源码根目录用 Bash 运行下例。它在临时仓库做一次本地检查，不访问平台，不上传。确认所有调用都已结束后再用 `seal` 收尾。收尾成功后该任务不再接受派发或恢复。

```bash
private=$(mktemp -d "${TMPDIR:-/tmp}/iloop.XXXXXXXX") && (
  set -euo pipefail
  umask 077
  unset ILOOP_RUN_ID ILOOP_CONTEXT ILOOP_EVENTS_FD
  scripts="$PWD/scripts"
  dir="$private/task"
  git init -q -b riper/42 "$private/repo"
  cd "$private/repo"
  from=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ctx=$(bash "$scripts/host.sh" start "$dir" 42)
  bash "$scripts/host.sh" call "$dir" "$ctx" --capture standard --role reviewer guard reviewer 42
  set -C
  bash "$scripts/host.sh" seal "$dir" "$ctx" > "$private/seal"
  bash "$scripts/host.sh" snapshot "$dir" > "$private/host.txt"
  sleep 1
  to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '%s %s %s\n' "$from" "$to" "$to" > "$private/window"
  bash "$scripts/metrics.sh" host-report "$from" "$to" "$to" --seal "$private/seal" < "$private/host.txt"
)
```

预期 `05 completeness state=complete` 且 `rates=task`。`06 action guard` 从 `registered` 到 `attributed` 六项均为 1。缺少收尾记录时整任务完整性未知。即使完整也仅涵盖登记过的调用。将 `seal` 与 `host.txt` 分开保管，保留 `window`，删除临时目录前先看[离线复算与清理](references/window-metrics.md#host-seal)。

在获准读取的真实任务中，开启采集的 v2 顶层 `issue get 42 --strict` 无论成功或失败都发一条 `issue.get.strict` 终态，不含工单及评论正文。普通和历史 `issue.get` 仍不计入应发。

### 从宿主报告定位失败

含 #130 的版本在开启 `--capture` 时保留脱敏结果。加 `snapshot "$dir" --results` 显式导出，可同时用 `--timing`。从源码根目录用 Bash 执行下面的本地示例。它在临时仓库的 `riper/8` 上检查工单 7，预期提示分支不一致并退出 1。第二份报告只读旧格式，不会再次执行命令。

```bash
(
  set -euo pipefail
  umask 077
  scripts="$PWD/scripts"
  private=$(mktemp -d "${TMPDIR:-/tmp}/iloop.XXXXXXXX")
  cd "$private"
  git init -q -b riper/8 repo
  cd repo
  dir="$private/task"
  from=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  ctx=$(bash "$scripts/host.sh" start "$dir" 7)
  rc=0
  bash "$scripts/host.sh" call "$dir" "$ctx" --capture standard \
    --role reviewer guard reviewer 7 || rc=$?
  test "$rc" = 1
  sleep 1
  to=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  bash "$scripts/host.sh" snapshot "$dir" --results > "$private/results.txt"
  bash "$scripts/metrics.sh" host-report "$from" "$to" "$to" < "$private/results.txt"
  bash "$scripts/host.sh" snapshot "$dir" |
    bash "$scripts/metrics.sh" host-report "$from" "$to" "$to"
)
```

首份报告送达和归属均为 1/1。看 `04 commands` 的 `failed=1` 和 `success_share=0/1`，再查 `33 command 1 guard failed`，进程码和事件码均为 1。第二份显示 `unknown:no-results`。旧读取器请省略扩展选项。写入异常时分开看命令、平台核验和私有交接，勿自动重发。详见[逐槽结果与缺测](references/window-metrics.md#command-results)。

## 核对写入结果

含 #121 的源码即使关闭事件采集，也会核验关票、评论、认领、释放、推送和创建 PR。v2 分开看 `write_exit_code`、`verification` 和最终 `exit_code`。例如关票已生效但丢回执时，可同时看到原码 11、`confirmed` 和最终码 11。若原码 0 却仍开放，则为 `mismatch`，最终退出非零。证据不足保留 `unknown`。

失败先停止，用 `task --role reviewer issue get 42 --strict` 核对目标及评论，仅同文不能认定本次已写。推送核对远端完整引用与已验收 SHA。PR 用 `integration pr-list` 和 `pr-view` 核对唯一匹配的仓库、编号、base、head 和 PR head SHA。禁止重发。详见[只读恢复](references/runtime-output.md#write-recovery)和[交付核验](references/integration.md#delivery-checks)。

## 核对 QA 重试计数

以下适用于含 #120 的源码。沿用上文绑定的 `task`，在目标仓库中将 42 和角色换成实际值。

```bash
task --role reviewer issue list --state open --with-retry --with-claim
task --role reviewer issue retry 42 get
```

标签读全且无重试标签时返回 `0`，唯一合法标签返回 `1`、`2` 或 `3`。自动选票跳过 3 和异常行，逐票说明原因。多值 `conflict`、同值重复 `duplicate`、非法值 `invalid` 或读取不全 `unknown` 时，单票 `get` 非零退出且不输出数字。整批不可信则停止。仅在旧 CLI 明确提示缺少能力时才逐票补查后选择。

若原计数为 1 且确认 FAIL，QA 先发布并核实唯一的正式报告，再执行一次 `task --role reviewer issue retry 42 incr --expect 1`。丢回执时暂停，核对原报告、后续变动和现值。若证据一致且确认本轮已到 2，只补缺失交接，禁止重放自增。详见[事件示例与恢复](references/runtime-output.md#retry-recovery)。

**重置命令迁移**。旧的 `issue retry 42 reset` 会被拒绝。仅当用户明确授权重置本票后，planner、developer 或 reviewer 才可按实际角色执行 `task --role reviewer issue retry 42 reset --confirm-reset 42`。两处票号一同替换，重复票号只能防误触，不能授予权限。回读确认本族为空才报告已清零。

## 按窗口复算

含 #115 的源码提供只读统计工具。在仓库根目录执行下面的离线样例。三个时间依次是含起点、不含终点、证据截止点，均带时区。

```bash
bash scripts/metrics.sh report example.org/team/project \
  2026-12-01T10:00:00Z 2026-12-01T10:30:00Z 2026-12-01T10:40:00Z <<'DATA'
snapshot v1 example.org/team/project sample fixture
ticket 1 complete
ticket 2 complete
ticket 3 complete
review 1 11 manual 2026-12-01T10:00:00Z 1 pass none
review 2 21 manual 2026-12-01T10:05:00Z 1 fail 2026-12-01T10:20:00Z
review 2 22 manual 2026-12-01T10:25:00Z 2 pass none
review 3 31 manual 2026-12-01T10:20:00Z 1 unknown ?
DATA
```

首过和返工各为 1/2，票 3 待核实。`unknown:no-reliable-ledger` 表示没有独立调用清单，单独重放收到的事件不能提供覆盖率分母。

真实取证须在目标仓库内将 `bash /path/to/iloop/scripts/metrics.sh select example.org/team/project 1 2` 换为实际路径、origin 和获准读取的票号。显式保存输出，用 `issue get N --strict` 核对数字定位，补记事实与时间后再确认 QA 历史是否完整。保留 `history` 来源。用上例的 `report` 参数和 `< snapshot.txt` 离线复算。见[输入字段、分母和差异核对](references/window-metrics.md)。

含 #123 的源码可用 `metrics.sh timeline HOST/OWNER/REPO N` 只读获取一张或多张获准工单的历史。每次关闭都要复核交付依据，重开后再关也要单独核对。等待和阻塞轨迹完整才能计算阶段净时长。先试[离线样例与复核步骤](references/window-metrics.md#timeline)，无需访问平台。

### 按关票事件追溯 QA 轮次

含 #132 的版本在正式 QA 评论首行写 `<!-- iloop-qa v1 N ROUND VERDICT SHA -->`。轮次按票从 1 连续编号，判定填 `pass`、`fail` 或 `unknown`，提交号用完整验收 SHA。核实 PR/MR 后另发交付评论，首行写 `<!-- iloop-delivery v1 N ROUND QA_ID SHA HOST/OWNER/REPO PR BASE HEAD -->`，引用通过报告的数字评论 ID 和同一提交。关票前回读确认。其他链接可留在正文。

用 `timeline` 采集后以 `report` 复算，按 `16 delivery` 从关闭 ID 追到两条评论和对应 PR。后续合并不能证明原交付顺序。保留旧评论原样。见[两条评论示例](references/integration.md#delivery-declarations)与[双链接离线复算](references/window-metrics.md#delivery-replay)。

## 认领、交接和释放

当前源码为每次认领单独生成匿名编号。平台仍显示其自身的作者信息。用 `issue claim 42 get` 核对占用，已认领的工单应跳过。陈旧或有争议的认领交人工判断。

含 #121 的源码改用私有 fd 4 交接原始引用，停止从标准输出提取回执。下例**会写入平台**。在已授权的 Bash 工作流中建立工作区后，沿用上文的 `task`，替换票号与角色，关闭命令跟踪。按示例顺序先将 fd 4 连到捕获管道，再丢弃普通输出。fd 3 留给事件。

```bash
set +x
unset ref
claim_rc=0
ref=$(ILOOP_CLAIM_FD=4 task --role developer issue claim 42 claim 4>&1 >/dev/null) || claim_rc=$?
```

宿主只在本任务内私下保存 `ref`，跨 Shell、角色和恢复继续使用。`claim_rc` 非零或 `ref` 缺失时，保留已有回执，停下核对。标签可能已生效，勿再次认领。独立确认有权释放后，仅向该命令传回原引用。旧版有效 v1 引用仍可用。

```bash
ILOOP_CLAIM_REF="${ref:?}" task --role reviewer issue claim 42 release && unset ref
```

分别核对标签与两条审计评论的工单、动作、匿名号。缺少引用、记录冲突或缺页时，停止自动移除。禁止从公开评论重建回执。详见[回执核对与恢复](references/runtime-output.md#claim-receipts)。

## 第三方 Issue 接入

`/iloop <N>` 和裸 `/iloop` 经确认的目标都会先判断是否需要接入。外部或来源未知、尚无有效接入记录的 Issue 交给 Planner，先查证，再修标签：

1. 读取正文、评论、来源与既有阶段证据。缺陷调查复现条件与根因，需求核对场景与范围；区分事实、假设和未知，信息不足时暂停澄清。
2. 在原 Issue 记录查证结论，按角色权限最小修正优先级与阶段标签。保留无关标签、合法阶段进度、重试计数和认领历史，写后回读核验。
3. 回到常规 RIPER 分发。复用有效接入证据，仅复核实质变化；接入记录不替代规格或冻结计划。

`issue get <N> --strict` 在正文或评论的 CLI 调用失败时停止，不保证分页完整或内容语义正确。详见[接入协议](references/issue-intake.md)与[接入记录模板](templates/intake.md)。

接入按内容区分咨询、配置/文档问题、缺陷和需求，提供答疑结束、等待信息、重复关联、不采纳、进入研发、关联贡献等出口。支持结束不等于研发验收通过；支持关闭须满足接入协议规定的维护者明确授权。

外部贡献使用 `/iloop pr N` 或 `/iloop mr N`。三角色可用 `integration pr-view N` 只读；GitHub 获取扩展元数据，GitLab/tea 原生详情缺字段时先暂停补证。[贡献接入协议](references/contribution-intake.md)规定关联需求、保留作者复用代码、重新验收与防重复交付。流程由维护者调用，不是后台客服机器人。

## 运行时反馈闭环

角色操作被拒绝、guard 越界或阶段证据缺失时，先纠偏当前任务。`scripts/feedback.sh draft` 仅输出有限字段的离线草稿，不写文件、不自动上报。向维护仓库写入前，Agent 必须脱敏、查重，并取得对本次写入的授权。

`scripts/feedback.sh add|list|show|dismiss|reported` 管理本地纠错队列，默认存于 `~/.agents/iloop-feedback/entries/`，可用 `ILOOP_FEEDBACK_DIR` 覆盖。只收集 bug、协议错误、误导性文档和错误体验，不收功能建议；队列命令离线执行，不代为上报。拒绝的条目进入 dismissed 终态，已上报条目回填 Issue URL。闭环终点或 buffer 挂起/退出时呈报待上报条目，向上游写入前逐条审阅与授权。队列是用户数据，与运行事件日志分开，升级 Skill 时保留。

正向结果包括成功拦截、安全恢复、反馈促成回归修复和误报纠正。修复发布后仍处于“待观察”，有后续运行证据才能标为“已验证”。反馈不替代产品验收，也不自动消耗 QA 重试次数。详见[反馈协议](references/feedback-loop.md)。

## 集成交付与发布

QA PASS → `riper-verified` → 推送并核验 PR 交付 → 写回证据 → 关闭 Issue 并释放认领。验收通过、PR 交付、进入上游与版本发布是不同里程碑。离线或仅本地合并时 Issue 保持 open；清理工作区要求确认已进入上游。

合并 PR 与稳定版发布另需授权。完整稳定发布必须在全套测试通过后，创建新 tag 和对应的 GitHub Release。详见[集成与发布契约](references/integration.md)。

## 安装最新稳定版

将下面这一句话交给能够操作 Git 的 Agent：

> 请从 `https://github.com/askdaddy/Git-Issue-Loop-Skill.git` 安装最新版 `iloop` 到 `~/.agents/skills/iloop`；若已有同源安装则仅在无本地修改时安全更新，否则停止并报告冲突；安装完成后验证 `SKILL.md`。

这里的“最新版”指远端最高的稳定 `vX.Y.Z` Git tag，不跟踪 `main`，也不安装 alpha、beta 或 RC 等预发布版本。成功后，Agent 应报告实际解析的 tag 与 commit SHA。

完整的暂存、校验、备份、更新和回滚协议见 [INSTALL.md](INSTALL.md)；其机器可读版本见 [skill-manifest.json](skill-manifest.json)。同源更新时旧安装备份为 `~/.agents/backups/iloop.backup-<时间戳>`（不在 `skills/` 下；隐藏前缀不足以避免部分宿主把点目录登记为第二条 `/iloop`）。暂存克隆到 `${TMPDIR:-/tmp}/iloop.staging-<随机值>`。同源更新时先 clone staging，再按 staging 内契约做备份与切换；新安装验证通过后只保留最近一份备份，更早的 `iloop.backup-*` 会被清理。

> 必须先发布至少一个稳定 `vX.Y.Z` tag，“安装最新版”才可用。若找不到稳定 tag，合规的 Agent 必须 fail closed，不能退化安装 `main`。

## 快速开始

1. 刷新 Agent 宿主会话，使其发现 `~/.agents/skills/iloop`。
2. 打开目标 Git 仓库，并在该仓库根目录执行环境自检：

   ```bash
   ~/.agents/skills/iloop/scripts/git-ops.sh doctor
   ```

3. 若自检提示缺少 CLI 或未授权，请由使用者自行完成安装和授权；不要将 token 写入仓库，也不要要求 Agent 代填凭据。
4. 输入 `/iloop`：不带参数时会自动挑选最该处理的 1 个 open Issue，并先呈报候选清单与理由等你确认；也可以直接给 Issue 编号、给一句目标，或让 Agent 只排计划、只做验收。

常用调用：

| 调用 | 行为 |
|---|---|
| `/iloop` | 呈报候选并等待确认，每次处理一个 Issue。 |
| `/iloop #44` | 读取目标、判断接入需要，再按证据续跑当前阶段。 |
| `/iloop 我要实现 X` | 先起草目标 Issue，经确认后创建。 |
| `/iloop help` | 仅显示用法与本地版本，不进入闭环，也不激活 buffer。 |
| `/iloop docs` 或 `/iloop docs audit <范围>` | 在对话中报告发现，本地盘点可跳过自检。 |
| `/iloop docs align D1` | 仅预览选中项的修复。 |
| `/iloop exit` | 显性退出 buffer，输出交接摘要；不关 Issue、不自动释放认领。 |
| `排 plan，不要执行` | 在请求范围内推进，计划完成后停止。 |
| `用决策架构师比较这两个方案` | 在当前阶段与范围内选择对应思考视角。 |

进入 buffer 后，中途回答确认、补充需求或提问都不会退出；回复会从挂起点继续。只有显性退出或新会话才离开。

首次在一个仓库中使用时，可初始化标签体系：

```bash
~/.agents/skills/iloop/scripts/git-ops.sh labels init
```

`labels init` 在 GitHub / GitLab 更新已有标签的颜色和描述；tea 路径只跳过已有标签。doctor 仅检查标签名称是否齐全，不证明更新能力可用。glab 1.130.0 的 ID 更新兼容与失败排查见 [CLI 指南](references/cli-setup.md#标签体系初始化)。

自由标签可用 `issue label N add "area/cli"` 添加。包装器先查仓库标签，缺失才补建，已有颜色和描述保持不变；列表读取失败时不会盲目创建，添加成功仍可证明标签已存在。优先级、状态、重试和认领标签继续使用各自专用操作。详见 [CLI 指南](references/cli-setup.md#自由标签补建)。

## 运行要求

- Git，以及会从 `~/.agents/skills/` 加载 Skill 的 Agent 宿主。
- macOS，或在 Git Bash 中运行随附脚本的 Windows。当前尚未声明支持 Linux。
- 与目标 remote 对应的官方 Issue CLI：GitHub 使用 `gh`，GitLab 使用 `glab`，Gitea / Forgejo 使用 `tea`。
- 一个已完成授权、且有 Issue 与标签读写权限的 CLI 账号。

平台相关的安装与授权说明见 [references/cli-setup.md](references/cli-setup.md)。

## 项目结构

```text
SKILL.md                 Skill 契约与 RIPER 工作流
INSTALL.md               Agent 管理的 Git 安装协议
skill-manifest.json      机器可读的安装契约
scripts/git-ops.sh       平台路由、Issue 操作与安全约束
scripts/check-update.sh  对照远端最高稳定 tag 检查已安装 Skill 是否有更新
scripts/feedback.sh      离线反馈草稿与全局纠错反馈队列
scripts/metrics.sh        只读取证与按窗口离线复算
scripts/host.sh           可选的单任务派发登记、收尾与快照导出
scripts/run.sh            任务绑定、摘要渲染与事件去重
scripts/claim-receipt.sh  认领回执与当前工单记录核对
scripts/summary.sh        获授权的阶段摘要写回与核对
scripts/runtime-events.sh 可选的 fd3 NDJSON 运行事件输出
scripts/integration.sh   由 git-ops.sh 加载的推送、PR、Release 与清理操作
roles/                   Planner、Developer、Reviewer 的角色说明
templates/               intake、spec、design、plan、verify-report 与阶段摘要模板
references/              CLI 配置、接入、反馈、集成、运行时输出、思考方法、最少代码梯子与 Well-Docs
test/                    shell 不变量测试与人工协议场景走查
CHANGELOG.md             稳定版本变更记录
docs/README.md           当前文档入口、维护检查与历史材料说明
docs/issues/1/           保留的历史自举记录，不是当前规范
docs/issues/<N>/         新阶段文档仅在远程 Issue 平台不可用时降级写入
```

## 项目维护

本仓库是静态 Skill 与 Bash 脚本，没有 Node 依赖安装或打包步骤。文档导航、离线回归、真实冒烟前提及历史材料边界见 [docs/README.md](docs/README.md)。文档、脚本行为和发布版本应分别按其拥有的源文件核对；历史 Issue 计划不作为当前规范。

在已有仓库运行 `./scripts/git-ops.sh smoke read` 可验证 Issue 读取。真实写入测试前，按[冒烟沙箱指南](references/cli-setup.md#冒烟沙箱)核对清理权限和沙箱清单。

## 稳定版发布约定

`main` 是开发分支。每个稳定版都必须创建新的、不可复用的 `vX.Y.Z` tag，并发布对应的 GitHub Release 记录变更说明。预发布版本必须使用类似 `-beta.1` 的 SemVer 后缀，默认安装器会自动跳过。改动安装协议（`INSTALL.md` 或 `skill-manifest.json` 的 `installation`）必须随新的稳定 `vX.Y.Z` tag 发布。

规范性工作流规则见 [SKILL.md](SKILL.md)。英文版项目介绍见 [README.md](README.md)，稳定版本历史见 [CHANGELOG.md](CHANGELOG.md)。

## 安全修复标签

`issue priority`、`issue status` 与 `issue retry incr/reset` 写标签前，由官方 CLI 正向确认目标是 Issue；PR、元数据无法确认或旧 CLI 不支持可靠格式时停止，禁止静默放行。其他 Issue 命令尚未统一类型检查。

在 v0.6.24 之后包含 #112 的版本中，普通优先级和阶段设置先确认同族没有冲突，再添加目标。写后回读确认同族只剩规范目标才报告成功。

例如，添加返回 0 但写后读取失败，先停止分发。把角色和编号换成当前值，执行 `./scripts/git-ops.sh --role planner issue get N --strict`，核对实际标签与最新认领评论后再决定。失败时可能已写入，勿自动重试或回滚。详见[事件判定](references/runtime-output.md#label-results)。

有明确理由的修复可用 `--role planner issue priority N none` 或 `--role <角色> issue status N none`。状态清空仅限该角色有权设置的实际状态，混有无权状态时整体拒绝。操作保留无关标签，删除后回读确认。无角色、读取或删除失败、族标签残留均不能报告成功。不清 retry/claim，不绕过接入和终态保护，不提供历史 PR 标签修复例外。多次请求之间没有事务保证。
