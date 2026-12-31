# 按时间窗口复算 iloop 指标

适用于含 #115 的源码。旧版 v0.6.24 没有本入口。工具沿用 Bash、awk 和 sort。`select` 仅在指定仓库里读取指定工单，`report` 只读标准输入，输出到标准输出。两者都不自动保存历史。先跑 [中文样例](../README_CN.md#按窗口复算)或 [English example](../README.md#recalculate-a-reporting-window)。含 #122 的独立派发记录使用[单任务报告](#host-report)。含 #123 的源码可按[工单时间线](#timeline)核对每次关闭和阶段耗时。

## 1. 获取可追溯的样本

在获准读取的项目里，用 Skill 的实际绝对路径。下面的仓库与编号均为示例。重定向文件是操作者明确保留的快照，放在项目外，限制访问。没有网络或账号时直接从已有授权快照开始。

```bash
bash /path/to/iloop/scripts/metrics.sh select example.org/team/project 1 2 > /private/sample.txt
bash /path/to/iloop/scripts/git-ops.sh --role planner issue get 1 --strict
```

- 选择器要求唯一 remote 为 origin，且给出的主机和项目路径与 HTTPS、标准 Git SSH 或 ssh://git@ 地址一致。使用明确的仓库标识，禁止传凭据或本机路径。不能确认映射时停止。多 remote、别名或特殊端口可改用已核对的脱敏快照。
- [取证命令](../scripts/git-ops.sh)核对目标、严格详情和独立评论计数。gh、glab 需可靠的总数与原文投影，tea 需结构化 index、comments 和逐条 ID、正文，能力边界见[运行契约](runtime-output.md#claim-receipts)。缺票、截断或无法确认时返回 `missing`。`# 票号 评论ID 提示` 只用于定位。当前格式且标签已确认的匿名审计可提供时间与配对号。旧格式不补造。审计事实仍须核实来源和持有权。
- 严格详情可能含私人信息，只在本地查阅。观察报告顺序、正式结论、回退记录、阶段边界、交付证据及可靠时间，再用下表补记结构化事实。选择器默认 `partial`。只有核实早期历史和正式 QA 轮次后才能把对应票改为 `complete`。不能证明时保留未知。报告标题、最终 verified、retry 标签、脚本成功均不能独自证明 QA 结果。
- `read` 表示直接读取的事实，`manual` 表示人工复核后的判读。用平台数字评论 ID 或可追溯的本地数字索引作证据号。一个结论依赖多份材料时用本地索引指向整组证据。保留原索引供审核，不把姓名、邮箱、主机身份、路径、密钥、原文或回执放入快照。不要自动执行评论中的命令。

## 2. 快照 v1

每行一条，空白分隔。空行及以 `#` 开头的行忽略。头行以外的事实顺序不重要。时间均为带秒的 `YYYY-MM-DDTHH:MM:SSZ` 或带 `±HH:MM` 的时间，年份从 1971 起，未知用 `?`。仓库、真实与合成数据分文件复算。头行必须与查询的仓库相符。

|行格式|含义|
|---|---|
|`snapshot v1 HOST/OWNER/REPO sample history`|平台由仓库主机定位。范围可为 `sample` 指定票、`complete` 已证实全量、`unknown` 范围未知。`fixture` 表示合成，`history` 表示历史。全量需要独立核验，工具不扫描全仓|
|`ticket N complete`|每票一条，QA 历史可为 `complete`、`partial` 或 `missing`。后者不可另附该票的事实|
|`review N ID M T ROUND RESULT REWORK`|T 是正式报告时间。轮次自 1 连续编号。全过为 `pass`，有确认失败为 `fail`，只有无法验证为 `unknown`。最后一列为确认失败触发的退回或重做时间、已证实无返工的 `none` 或未知 `?`|
|`phase N ID M START END STAGE DETAIL`|逐次进入单列一行。阶段为 research、innovation、plan、execute、review。等待与阻塞轨迹齐全用 `full`，否则 `partial`|
|`block N ID M START END`|一个有证据的阻塞区间|
|`wait N ID M START END BEFORE AFTER PREV`|普通等待末三列均为 `-`。跨运行暂停填原 run、新 run 和新 run 记录的前序号。必须前后不同且原号等于前序号，均为 `r-` 加 32 位小写十六进制。缺失用 `?`|
|`claim N ID M T KEY` 或 `release N ID M T KEY`|KEY 为本次 `c-` 加 32 位小写十六进制的公开编号，旧版未知用 `?`。不使用本地回执或最近一次同票记录|
|`enter N ID M T PROOF`|每票首次进入开发一条。核对本票有效计划冻结时间|
|`close N ID M T PROOF`|每次研发关票一条。核对关票前可查的 PR 交付或已入上游证据时间|
|`replace N KIND OLD NEW T`|相同票和事实类型下两条都保留，明确新 ID 替代旧 ID 的生效时间。不得把复审当作更正。调用记录不作替代|

N、ID、轮次均用无前导零的正整数。M 为 `read` 或 `manual`。一次机会的 PROOF 用最早可证实的有效依据时间、明确违反的 `breach`、证据不足的 `?` 或不适用的 `na`（如支持性关闭）。同秒且顺序不可知时保持未知。每个适用机会必须入表，即使 PROOF 缺失。缺行无法由工具猜出。票号、类型、证据号相同且逐字相同的行只用一次，异文报错。不同 ID 的同轮矛盾资料须复核或显式更正。

## 3. 计算和解释

```bash
bash /path/to/iloop/scripts/metrics.sh report example.org/team/project \
  2026-12-01T10:00:00Z 2026-12-01T10:30:00Z 2026-12-01T10:40:00Z < /private/sample.txt
```

窗口是左闭右开区间，统一按 UTC 计算，截止点含本秒且不得早于窗口终点。保留窗口外判断首次、复审或跨窗所需的证据。报告按行首排序，`00–04` 是范围与汇总，`10–11` 定位工单与证据，`12–16` 追溯时间线，`20–24` 解释每项判定和区间，`30–31` 用于事件对账。区间数字端点是 UTC Unix 秒。

- `first-pass` 以首份正式 QA 报告入窗的票为群体，首过票数除以首轮可判定的票数。`rework` 以同一群体中返工与否可判定的票为分母，至少一轮已确认退回重做的票为分子，另列已确认轮数。首轮混有待验与明确失败按失败。只有无法验证的首轮单列。复审不改变首轮。仅报告 FAIL 而返工轨迹不明时 REWORK 必须填 `?`。
- 阶段按闭合实例裁剪至窗口，先合并同票重叠区间。阻塞优先于等待。`-net` 仅扣除已核实的等待和阻塞并集。等待及阻塞的有效数是合并后的段数，未知和排除数按不能合并的输入段计。认领按同票唯一匿名号配对，缺键的端点逐条保留。未结束或晚于截止才结束不补时。均值以对应的有效段数为分母。这些时间不代表人工工时。
- `enter` 和 `close` 按机会发生时间分条计算。`yes` 为符合，`no` 为有确证的偏差。两者之和是可判定分母。未知与不适用单列，若没有可判定机会则不显示比例。不要混合两条规则计算个人得分。

<a id="timeline"></a>
### 3.1 按工单时间线复核关闭与阶段耗时

含 #123 的 `timeline` 在快照 v1 中增加带来源的事件。旧快照仍用原命令复算。早期版本不能读取新增行。保留原件，在副本中补充人工核对结果。

**先离线试算**。在 Skill 根目录运行，无需账号或网络。合成样例假设已分别查明两次关闭的最早有效交付记录，并核实全部等待和阻塞。

```bash
bash scripts/metrics.sh report github.com/example/project \
  2026-12-01T10:00:00Z 2026-12-01T10:30:00Z 2026-12-01T10:40:00Z <<'DATA'
snapshot v1 github.com/example/project sample fixture
ticket 42 partial
stream 42 gh 1 2026-12-01T10:45:00Z complete ok
point 42 gh 101 2026-12-01T10:00:00Z add execute
point 42 gh 102 2026-12-01T10:06:00Z note -
point 42 gh 103 2026-12-01T10:10:00Z drop execute
point 42 gh 104 2026-12-01T10:11:00Z add blocked
point 42 gh 105 2026-12-01T10:16:00Z note -
point 42 gh 106 2026-12-01T10:21:00Z drop blocked
point 42 gh 107 2026-12-01T10:22:00Z note 7
point 42 gh 108 2026-12-01T10:23:00Z close -
point 42 gh 109 2026-12-01T10:24:00Z reopen -
point 42 gh 110 2026-12-01T10:25:00Z close -
point 42 gh 111 2026-12-01T10:26:00Z note 8
basis 42 108 107 7
basis 42 110 111 8
pause 42 102 105
trail 42 full
DATA
```

- 查 `14 closure`。关闭 108 前已有评论 107 的依据，判 `yes`。重开 109 后，关闭 110 早于评论 111，判 `no`，合计 1/2。去掉第二条 `basis` 再算，110 应为未知，可判定的只有 108。
- `execute` 跨度 600 秒，扣除其中 240 秒等待，净 360 秒。全窗等待 300 秒，阻塞 600 秒，重叠的 300 秒只算阻塞。去掉 `trail` 再算，跨度仍可见，净值未知。`ticket 42 partial` 表示正式 QA 历史尚未查全。
- 把 `complete ok` 换成 `partial page` 模拟缺页。两次关闭都应显示 `unknown incomplete-source`，汇总为 `unknown:no-decidable-sample`，阶段净值也未知。

**获准后读取真实工单**。在目标仓库内把路径、唯一 origin 对应的仓库标识、一个或多个正整数票号换成实际值。输出选用仓库外私有目录中的新文件。保留 `history` 头，按第 3 节替换仓库、窗口和输入文件后离线复算。

```bash
(umask 077 && set -C &&
  bash /path/to/iloop/scripts/metrics.sh timeline example.org/team/project 42 > /private/timeline.txt)
```

经 `git-ops.sh` 路由到已授权的官方 CLI。全部请求使用 GET，先读指定票的元数据，核对同仓、类型与编号后分页读取下表来源。不会初始化、认领、修复或写入平台。

|平台与来源|读取范围与限制|
|---|---|
|GitHub · `gh`|用 `gh api` 读取 `timeline` 的标签变更、关闭、重开、评论和同仓 PR 引用|
|GitLab · `gl-state`、`gl-label`、`gl-note`、`gl-mr`|用 `glab api` 分读 `resource_state_events`、`resource_label_events`、`notes`、`related_merge_requests`。首次打开不算重开。关联 MR 的创建时间只能定位候选|
|Gitea / Forgejo · `tea`|用 `tea api` 读取 `timeline`，按部署可用字段识别标签、关闭、重开、评论和 PR 引用。此路径使用本地已有的可选 `jq`，缺失时降级，不自动安装。gh、glab 使用各自内置的 `--jq`|

**先查来源，再查事件**。票号 N、事件或评论 ID、PR/MR 编号均为正整数。平台时刻与脚本观察时刻分列，均为 UTC 整秒，格式为 `YYYY-MM-DDTHH:MM:SSZ`。允许事后读取旧记录。晚于截止的事件标为 `after-cutoff`，晚于本来源观察时刻的事件须回查时钟和快照。

|新增行|用途|
|---|---|
|`stream N SOURCE PAGES OBSERVED STATUS REASON`|来源、成功读取页数、脚本观察时间、完整度和原因。页数包括为确认结束而读取的空页，首页失败为 0。逐流检查 `complete ok`、`partial` 或 `missing`|
|`point N SOURCE ID UTC KIND VALUE`|按票、来源和稳定 ID 去重。同键异文须回查。标签 `add/drop` 的值为 research、innovation、plan、execute、review、blocked 或 verified。`close/reopen` 的值为 `-`|
|`point` 的评论及引用|`note` 为未编辑评论，`edited` 为已编辑或无法确认。值为 `-` 或从同仓完整链接识别的唯一 PR/MR 号。评论时间仅表示发表时刻。GitLab 的 `system -` 只定位系统记录。`pr` 的值为关联编号|
|`candidate N SOURCE PR`|只有候选编号，缺少可用的事件定位或唯一关联。不得推断交付时间|

**逐票人工复核**。仅在获准范围内用 `issue get N --strict` 和 `integration pr-view PR编号` 回查，遵循[交付证据与关联](integration.md#delivery-checks)。按真实角色调用包装器。不要把原始详情、身份、路径、凭据或回执写入快照或报告。快照仍含仓库标识和数字定位，限制访问。

1. 每次关闭单独核对同票、本轮、未编辑的最早有效交付评论，确认当时的仓库、PR/MR、base、head 和验收提交，排除更早依据后才追加 `basis N 关闭ID 评论ID PR号`。编号须与 `note` 一致。若评论以可验证证据确认已进上游，`note` 值为 `-`，末列改填 `upstream`。只有提及、创建或后续合并时不填。缺必要来源、同秒无法排序或跨重开沿用旧依据均保留未知。没有可判定机会时不报比例。
2. 用标签增删定位阶段和阻塞。`verified` 仅作记录。若另一阶段在本阶段内开始但尚未结束，仍按阶段重叠处理。手工核对暂停与恢复的唯一对应关系，追加 `pause N 暂停评论ID 恢复评论ID`。使用未编辑的评论，跨运行另核实前序关系。单端缺失填 `?`，两端均缺时不造行。截止后才开始的暂停不参与本次计算。截止前已暂停、截止后才恢复时，受影响的阶段净值未知。查全等待与阻塞后才写 `trail N full`。缺结束或轨迹冲突不能补零。评论间隔不能估算人工工时。
3. 同票不要混用第 2 节的 `phase`、`block`、`wait`、`close`。无声明的旧票按原规则补 `review`，核实后才把 `ticket` 改为 `complete`。含[结构化声明](#delivery-replay)的票不要混入人工 QA 轮次或用 `basis` 覆盖冲突。认领可从同仓同票的 `select` 快照取 `claim/release` 行，仅按唯一匿名号配对。

**缺失排查**。命令失败先检查参数与 origin，丢弃失败输出。`ticket N missing` 先检查目标是否为工单、权限及 CLI 能力。

- 查 `12 stream` 页数和原因。`unavailable` 查来源支持和访问权限，`page` 查跳页、重复页、跨页事件 ID 重叠、中断或超过每个来源 1000 页的限制。即使总条数吻合，翻页时排序变化仍可能造成遗漏。`field` 查必要字段。报告中的 `missing absent` 表示快照缺少该来源行。任一来源不全时，关票顺序与阶段净值均保留未知。
- 按 `14 closure` 的依据和关联编号、`15 span` 的端点回查 `13 point`。有冲突时查看 `15 label` 或 `15 pause`。`overlap` 表示已发现阶段重叠。`possible-overlap` 表示另一阶段只有更早的开始或更晚的结束，无法排除重叠。此时保留已测得的阶段跨度，净值未知。首尾相接的阶段互不重叠。
- `13 candidate` 只能帮助定位。不能把读失败当成空历史，也不能用当前标签或最终合并状态回填。

<a id="delivery-replay"></a>
### 3.2 按关闭 ID 核对交付与正式 QA

含 #132 的版本从[两条正式评论](integration.md#delivery-declarations)提取声明。按上节采集时，GitHub 和 Gitea / Forgejo 从同仓读取指定 PR，GitLab 读取指定 MR。只用数字编号构造 GET 请求，不访问正文链接。核对仓库与编号、目标和来源分支、头提交及创建时间。详情在采集时读取，无法还原期间每次变动。PR 创建晚于交付声明或当前头提交与验收 SHA 不符时，保留未知。此检查不替代关票前的交付核验。

快照在原 `point` 行之外记录以下字段。SRC 是 `gh`、`tea` 或 `gl-note`。ID 取同来源的评论 ID，时间按对应 `point` 核对。没有正文、作者或认领回执。保留仓库标识、数字 ID 和提交号的文件仍应限制访问。

|新增行|含义|
|---|---|
|`qa N SRC ID v1 ROUND VERDICT SHA`|正式 QA 声明。票内轮次从 1 连续递增，判定为 `pass`、`fail` 或 `unknown`|
|`delivery N SRC ID v1 ROUND QA_ID PR SHA CHECK`|引用同票通过报告的数字 ID。仅 `verified` 表示详情吻合。其他结果为 `wrong-repo`、`wrong-pr`、`wrong-branch`、`wrong-sha`、`missing-pr`、`late-pr` 或 `missing-field`|
|`defect N SRC ID KIND REASON`|声明异常。KIND 为 `qa`、`delivery` 或 `both`。检查 `malformed`、`edited`、`duplicate`、`wrong-issue`、`wrong-repo`、`wrong-branch` 或 `unsupported-version`|

**双链接离线复算**　在源码根目录运行。以下合成样例模拟交付评论 107 同时引用基线 #6 和本次交付 #7，快照中的 `verified` 模拟已完成的详情核对。真实快照由采集器生成，不手填核验结论。

```bash
bash scripts/metrics.sh report github.com/example/project \
  2026-12-01T10:00:00Z 2026-12-01T10:30:00Z 2026-12-01T10:40:00Z <<'DATA'
snapshot v1 github.com/example/project sample fixture
ticket 42 partial
stream 42 gh 1 2026-12-01T10:45:00Z complete ok
point 42 gh 106 2026-12-01T10:20:00Z note -
qa 42 gh 106 v1 1 pass aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
point 42 gh 107 2026-12-01T10:22:00Z note -
candidate 42 gh 6
candidate 42 gh 7
delivery 42 gh 107 v1 1 106 7 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa verified
point 42 gh 108 2026-12-01T10:23:00Z close -
DATA
```

- 查 `16 delivery 42 108`。预期 `mode=structured`、`note=107`、`qa=106`、`round=1`、`pr=7`、验收 `sha` 和 `yes`。交换两行 `candidate` 不影响结果。将 `verified` 改为 `wrong-sha` 时，模式仍为结构化，判定应为 `unknown`。旧数据仍可查 `14 closure`，人工依据为 `mode=manual`，没有依据为 `mode=unknown`。缺失的关联字段用 `?` 标记，不能凭候选链接补齐。
- 每次关闭独立核对。重开后须有本周期的有效 QA 和唯一交付。可证先关后交为 `no`。同秒无法排序、缺页、重复或冲突声明均不能证明符合。快照行原样重放不增加次数。
- 查 `24 review` 和 `02 rate final-pass`。只有包含结构化声明的报告才增加末轮通过率。与首验相同，按首轮入窗选票，以截止点末轮可判定的票为分母。样例首验、末轮通过各 1/1。来源完整、正式轮次从 1 连续且时间递增时可单独核对 QA，不把整票 `partial` 改成 `complete`。
- 结构化返工以失败后、下一轮前唯一的 `add plan` 为据，不能跨关闭或重开取证。若没有下一轮，最多观察到截止秒。失败本身不能证明已返工。

## 4. 可选的事件对账

调用前由宿主独立登记，按调用隔离 fd 3，不能用事后收到的事件生成调用清单。将以下行与工单事实一起提供。无清单仍可复算工单数据。

|行格式|含义|
|---|---|
|`ledger complete full`|清单完整度为 complete 或 unknown。捕获范围为 full 或 missing。只有能逐槽位确认捕获范围时才写 full|
|`call N SLOT M START VERSION ACTION MODE`|本快照内唯一正整数 SLOT。用调用开始时间、v1 或 v2、运行契约中的动作，及 on、off、nested（内部调用）。只计入窗且启用采集的受支持顶层调用|
|`event SLOT RAW`|同一独立槽位的原始单行终态，保留发射器原样及字段顺序。不要用格式化 JSON、摘要或运行号代替|

下面是**明确声明已检查所有槽位且确实没有收到终态**的合成反例。将其附加到双语样例的 DATA 结束行之前，覆盖为 0/1。将 `full` 改为 `missing` 后为无法判断。

```text
ledger complete full
call 1 1001 read 2026-12-01T10:12:00Z v2 guard on
```

分母按[版本覆盖表](runtime-output.md#v2-终态)独立确定。每个应发调用至多命中一个对应终态。同槽逐字重复不会增量，同一事件分给不同调用、原始记录冲突、孤立事件、缺可靠清单或无法确认捕获时不出覆盖率。无分母、未知与已知全漏分开。事件键只用于去重，统计比单纯重放多检查调用对应关系。旧 v1、原 v2 与含 #121 的[扩展写入事件](runtime-output.md#write-recovery)均按原格式读取，缺失字段不补造。命令单列整秒刻度，`zero-ticks` 指没有跨过秒边界，不能据此做短命令精确排名。

**区分事件覆盖与远端写入核验**。上例的 `guard` 属于事件覆盖分母。单独复查 #121 时，按独立调用记录筛出实际发起的关票、普通评论、认领、释放、推送与创建 PR，每次顶层写入计一次。排除本地检查、列表与详情、权限拒绝、无写入的幂等返回及内部回读。审计评论不重复计数。保留丢回执和读失败样本，分别列出 `confirmed / mismatch / unknown` 和缺失事件。该比率需单独复核，不能套用 `coverage call`。

<a id="host-report"></a>
## 5. 单任务宿主报告

从[宿主接入](runtime-output.md#host-dispatch)开始，按[中文示例](../README_CN.md#核对宿主派发)或[英文示例](../README.md#check-host-dispatch)运行。要保留可复算的输入，用下列命令替换示例子 shell 中最后的管道。实际使用时选择仓库外的新私有文件，保留文件位置和三个时间参数。

```bash
file="$private/host.txt"
asof=$to
(umask 077 && set -C && bash scripts/host.sh snapshot "$dir" > "$file") &&
  bash scripts/metrics.sh host-report "$from" "$to" "$asof" < "$file"
```

窗口和截止沿用第 3 节。以派发时间入窗，终态可晚于窗口，最迟为截止秒。每份导出只含一个任务，可跨恢复。不要拼接任务、复制目录中的绑定文件，或把导出追加到 `snapshot v1`。旧 `report` 依赖清单声明，不能补证标准入口和运行归属。

|空格分隔的记录|含义|
|---|---|
|`host v1 SCOPE TASK ISSUE COUNT`|首行。仓库范围与任务分别为 `s-`、`t-` 加 32 位小写十六进制。COUNT 是快照所列末序号，从未派发为 0。整次任务另查收尾记录|
|`dispatch SLOT TIME ENTRY VERSION ISSUE ACTION ROLE MODE RUN PREV`|启动前分配 SLOT，范围 1 到 COUNT。UTC 时间、实际入口、事件版本、票号、规范动作、角色、采集意图 `on/off` 和预期运行与前序|
|`started SLOT SCOPE TASK ISSUE`|启动时记录的范围、任务与票号|
|`finish SLOT STATUS CHANNEL`|`completed` 或 `interrupted`，捕获为 `reliable`、`failed` 或 `off`。完成不保证业务成功|
|`receipt SLOT VERSION ISSUE ACTION ROLE RUN PREV EVENT_ID TIME`|从终态提取的受限字段。这里的 receipt 与认领引用无关。事件号只去重，不能生成派发记录|
|`duplicate SLOT v1 EXTRA`|含 #131 的版本只在同次采集收到额外同文终态时记录重复次数，不含首条。重复快照行仍只算一次，旧数据无法反推重复次数|

|报告行|分子 / 分母|
|---|---|
|`entry`|经 `standard` 的调用 / 已证实启动的窗内顶层调用。分母包含 `inherited` 和 `direct`，与事件版本无关|
|`enabled`|开启采集的受支持调用 / 按[各版本契约](runtime-output.md#v2-终态)支持的调用。关闭仍计入分母|
|`delivery`|同槽匹配终态 / 已启用且受支持的调用。每槽至多一次，核对版本、票号、动作与时间|
|`attribution`|送达且仓库范围、任务、票号、角色、运行与前序正确 / 应发的全部 v2 调用。缺终态仍计分母。v1 单列 `unbound-v1`|

先查 `01 host`，再用 `30 slot` 核对 `02 rate`。各异常计数可能重叠。连续缺槽以 `gap-start` 标出起点。

- `missing-dispatch` 检查序号缺口，`not-started` 检查窗内启动证据。范围缺失、越界或启动不可证时，`observed` 只列可见计数，四项分母未知。`outside` 为窗外调用。
- `unsupported` 是已知不支持。`unknown-action` 保留入口计数，影响启用分母，开启时还影响送达及适用的归属分母。`off` 仅说明采集关闭。分母为零显示 `unknown:no-eligible-calls`。
- `missing-receipt` 或 `after-cutoff` 且捕获可靠才按未命中处理。中断、未完成、捕获失败或冲突导致的 `unknown:unreliable-evidence`、孤立终态导致的 `unknown:orphan` 均须检查逐槽证据。相同记录不重复计数，同一事件号跨槽冲突。禁止补发业务操作。
- 送达和归属独立。15 次 v2 应发若全部收到但缺少或错用运行号，送达为 15/15，归属为 0/15。查 `missing-run`、`wrong-run`、`wrong-previous` 等，首轮预期无前序时允许两端均为 `unknown`。

范围仅限本次接入。绕过派发器或连同范围边界一并遗失的调用无法追溯。真实宿主试点、隔离模拟、未接入的历史分别报告，不能从局部满分推断其他任务、全部宿主或 #112–#115 的实际覆盖率。

<a id="host-seal"></a>
### 核对整次任务与离线复算

含 #131 的版本可按[中文示例](../README_CN.md#核对整次任务)或[英文示例](../README.md#verify-a-complete-task)在新任务收尾后单独保留 `seal v1 SCOPE TASK ISSUE COUNT complete`。这行来自派发时另存的计数。用 `--seal FILE` 读取可信来源的独立文件，不拼入快照。旧任务只能看局部值。新动作和重复计数需用新版读取器。

1. 先看 `05 completeness`。`sealed` 为收尾数，`registered` 为实际登记数。`state=complete` 要求同范围、同任务、同票、已完成，且收尾数、快照上界及全部派发槽相符，含窗外槽。它只证明登记完整，不能证明每次都收到终态或命令成功。
2. `state=conflict` 时按 `reason` 查缺槽或数量不符。例如收尾数为 15，删掉第 15 槽再把上界改为 14，仍会出现 `count-mismatch`。缺收尾、未完成或错任务为 `unknown`。仅当完整且没有窗外派发时才显示 `rates=task`。`rates=window` 下只能引用可证的局部值。两份证据同时遗失或被协同改写时无法证明原始总数。
3. `06 action` 按窗内动作列出登记 `registered`、支持 `supported`、启用 `enabled`、应发 `expected`、匹配 `matched` 和正确归属 `attributed`。`enabled` 统计所有已启动且开启采集的调用，`expected` 仅计其中受支持的调用。旧 `issue.get` 仍列 `unsupported`，新版 v2 严格读取查 `issue.get.strict`。即使读取失败，其匹配终态仍计送达。无法识别的动作统一列在 `unknown` 下。
4. `07 window-counts` 按相同字段汇总窗内各动作的可见计数。若证据冲突导致无法判定动作或是否入窗，请查 `05 completeness` 和 `30 slot`，不要用可见计数推算整任务分母。
5. `missing` 为可靠采集但截止时未收到，`duplicates` 为采集时额外同文终态数，详见 `31 duplicate`。`misbound` 为已送达但归属错误或缺失的 v2 调用。结合 `01 host` 与 `30 slot` 区分停采、未支持、未知动作、中断、未结束、捕获失败、未启动与冲突，不把这些计数相加当作丢失量。

**独立复算**　仅保留 `host.txt`、独立收尾文件和三个时间参数。在另一环境使用相同版本的脚本，从源码根运行下例。把 `private` 指向这三份输入所在的私有目录。无需原工作树、任务句柄、平台或凭据。重复运行应得到相同的逐槽报告。

```bash
read -r from to asof < "$private/window" &&
  bash scripts/metrics.sh host-report "$from" "$to" "$asof" --seal "$private/seal" < "$private/host.txt"
```

**清理**　复算后核对临时目录路径及归属。仅删除示例创建的临时仓库、任务目录和不再需要的复算文件。真实任务先确认已结束、无需恢复并满足留存要求。不要归档整个任务目录、绑定文件、命令输出、原始事件或认领回执。

<a id="command-timing"></a>
### 5.1 单次命令耗时

使用含 #124 的版本。在[宿主示例](../README_CN.md#核对宿主派发)的新任务里，把第一次 guard 和最后的导出分别换成下面两行，其余步骤保留。只在有权执行的仓库试跑。

```bash
bash scripts/host.sh call "$dir" "$ctx" --capture --timing standard --role developer guard developer 42
bash scripts/host.sh snapshot "$dir" --timing | bash scripts/metrics.sh host-report "$from" "$to" "$to"
```

仍应送达 3/3。看 `03 duration host-command` 和 `32 timing`。仅首条计时且时钟可用时，3 次应发中 valid=1、unknown=2。全无能力时 valid=0、unknown=3。`0ms` 表示差值不足一个报告刻度。`missing` 表示没有该槽的计时，不能补零。旧事件的 `zero-ticks` 仅说明没有跨过 UTC 秒界。

扩展导出在宿主快照之后附加 `timings v1` 与独立行。第 4 节有真实对应关系的调用清单也可按同样格式提供计时。只关联同一调用，不能把完整宿主快照与旧清单拼接，也不能从旧事件反推毫秒。给旧读取器时用普通导出。

```text
timing SLOT v1 ISSUE EVENT_ID mono-ms VALUE
```

用独立登记的 SLOT 关联，核对工单与终态事件 ID。VALUE 是最多 15 位的非负整毫秒，或 `no-clock`（无能力或取样失败）、`reset`（时钟域改变）、`negative`（末样更小）、`invalid`（坏值）。同文重复只计一次。异文 `conflict`、错配 `mismatch`、坏记录和无可靠终态 `unverified-terminal` 只给未知。无法分配到当前应发槽的记录计入 `unassigned`。计时不能修复错票、非法终态或事件冲突。

`mono-ms` 采用[宿主的单调时钟](runtime-output.md#host-dispatch)，包含启动、采样和采集收尾。1 ms 是输出刻度，误差还受探针和调度开销影响。比较时固定命令、系统、负载、入口和采集方式，列样本量和独立参照的起止边界。UTC 用于划窗，单次命令耗时不得当作阶段净时长或研发工时。

## 6. 复算、差异与排障

固定仓库、范围、版本和截止点，将输出保存在操作者选定的位置，用 `diff -u before.txt after.txt` 比较。只改一条事实，再从明细定位到汇总。相同证据乱序后应无差异。窗口错误、错仓、冲突键和非法日期应修复源数据后再算，非零退出时丢弃输出。`partial` 先查首轮及缺页，`unknown-pair` 查两端凭据，`ambiguous-events` 核对独立槽位和重复 ID。禁止自动补写或重试业务操作。

按[离线维护检查](../docs/README.md#本地维护检查)运行回归。固定样例只验证计算规则。历史复查必须另列来源、版本和缺口，不能用样例命中率推断真实覆盖率或效率提升。

<a id="command-results"></a>
## 逐槽命令结果

含 #130 的版本可从[中文](../README_CN.md#从宿主报告定位失败)或[英文](../README.md#locate-a-failed-command)入口复现一次失败。对已开启采集的同一任务，用下面的命令同时检查结果和计时。省略 `--timing` 可单独核对结果。导出不补采旧数据。

```bash
bash scripts/host.sh snapshot "$dir" --results --timing |
  bash scripts/metrics.sh host-report "$from" "$to" "$asof"
```

### 先看分母，再定位异常

1. 核对 `01 host` 的缺口和 `02 rate attribution` 的分母。派发时间落入左闭右开窗口、已启动且应发的 v2 调用各占一槽。采集关闭、已知不支持及直调 v1 不计入命令结果。未接入的命令无法由快照证明。
2. `04 commands` 的 `observed` 为实际可列举的适用槽数，等于 `known + unknown`。已知数等于 `success + failed + partial + denied`。分母可信且非零时，`success_share` 为已证实成功数 / 全部适用数，缺测仍在分母中。仅能从中确认已证明的成功占比。分母不可证时 `applicable=unknown`，零分母或缺口均显示原因。无结果区的旧快照显示 `unknown:no-results`。有结果区但旧槽位没有结果时，逐槽保留未知。孤立结果不会创造调用，查看 `unassigned`。
3. `33 command SLOT ACTION VERDICT` 对应同号 `30 slot`。只在正常、可靠收尾、收到截止前或截止秒的匹配终态且归属正确时使用事件结果。进程和事件两项最终码都为零且事件为 success 才算成功，两个一致的非零码按事件区分失败、部分完成和拒绝。冲突时保留安全的来源值及原因，如 `exit-conflict` 和 `result-conflict`。错绑、重复冲突、缺失及中断不算成功。进程码可在终态缺失时独立显示。
4. 分别核对 `write_exit_code`、`verification`、`audit_exit_code`、`audit_verification` 和 `claim_ref_state`。例如写入码 11、最终码 11、partial、confirmed 表示调用异常但回读已符合目标。原码 0、最终码 1、mismatch 表示平台状态不符。标签和审计即使都确认，withheld 仍表示私有交接未完成。仅只读核查，不重发、不重建或自动释放。详见[来源与安全恢复](runtime-output.md#host-results)。

### 脱敏记录格式

`results v1` 标识扩展。两种记录共用前缀 `KIND SLOT v1 SCOPE TASK ISSUE ACTION ROLE RUN PREV`，按任务和序号关联到原始派发及启动证据。每行以空格分列。

|KIND|前缀后的字段（依次）|来源|
|---|---|---|
|`process`|`PROCESS_EXIT_CODE`|宿主从业务进程取得的最终码|
|`outcome`|`EVENT_ID RESULT EXIT_CODE WRITE_EXIT_CODE VERIFICATION AUDIT_EXIT_CODE AUDIT_VERIFICATION CLAIM_REF_STATE`|与本槽已匹配终态的事件 ID 一致的受限投影|

退出码只接受 0～255 或 unknown。字段枚举沿用[运行时契约](runtime-output.md#write-recovery)。无值的扩展列用 unknown 占位。报告按动作把不适用项标为 `na`，例如 guard 没有平台核验。原写入码仅用于关票、普通评论、认领、释放、推送和创建 PR。审计和私有交接仅用于认领、释放。适用但缺证据为 `unknown`，不能据此断定没有写入。

扩展行乱序或同文重复不改变结果。同槽同来源的矛盾、非法值或错误关联仅使相应结果不可用。基础快照格式错误仍按原规则拒绝。一次只读取一个任务，不拼接不同任务的扩展。
