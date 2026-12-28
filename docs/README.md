# 项目文档导航与维护

本项目由 Skill 指令、角色协议、模板与 Bash CLI 包装器组成；没有 Node 构建步骤。稳定版本见根目录 [README](../README_CN.md) 与 [CHANGELOG](../CHANGELOG.md)，开发中的文档调整不等于已发布或已同步到用户安装。

## 当前资料

| 内容 | 拥有该规则的文档或实现 |
|---|---|
| 项目介绍与快速开始 | [English](../README.md)、[简体中文](../README_CN.md) |
| 独立盘点与修复预览 | [盘点指南与证据样例](../references/docs-audit.md) · `/iloop docs audit docs/` 只读，`/iloop docs align D1` 仅预览 |
| 项目文档对齐与迭代收尾 | [Well-Docs 维护方法](../references/well-docs.md)、[核心规则](../SKILL.md#01-及时对齐项目文档)、[阶段模板](../templates/) |
| RIPER、角色权限与恢复 | [SKILL.md](../SKILL.md)、[角色文件](../roles/) |
| Chrome 调试的环境选择与 QA 证据（自 v0.6.24 起） | [按宿主复用 Profile、按需隔离与能力限制](../references/browser-profile.md) |
| 安装、备份、更新与回滚 | [INSTALL.md](../INSTALL.md)、[skill-manifest.json](../skill-manifest.json) |
| CLI 安装、授权与标签初始化 | [CLI 指南](../references/cli-setup.md) |
| 平台路由、标签、Issue 与 guard 的实际行为 | [git-ops.sh](../scripts/git-ops.sh) |
| 第三方报告与外部贡献 | [Issue 接入](../references/issue-intake.md)、[贡献接入](../references/contribution-intake.md) |
| 阶段思考方法与显式点名 | [思考方法](../references/thinking-methods.md)、[阶段模板](../templates/) |
| 最少代码原则 | [实现梯子](../references/lazy-ladder.md) |
| PR 交付与版本发布 | [集成契约](../references/integration.md)、[integration.sh](../scripts/integration.sh) |
| 按窗口复算与对账 | [统计口径、脱敏样例与验证](../references/window-metrics.md) · [只读入口](../scripts/metrics.sh) |
| 运行时事件、离线草稿与全局纠错队列 | [输出契约](../references/runtime-output.md)、[反馈协议](../references/feedback-loop.md)、[feedback.sh](../scripts/feedback.sh) |
| 阶段产物格式 | [templates/](../templates/) |
| 回归套件与人工协议场景 | [test/](../test/) |

脚本检查只覆盖实现中的权限、路径和命令条件，不证明阶段材料的语义质量。文档声明与实现有偏差时应记录差异并修复，不能用历史验收记录替代当前验证。

## 本地维护检查

在仓库根目录用 Bash 执行。即使当前终端已设置沙箱变量，也要让本地检查显式禁用真实写入。

```bash
# 在子 shell 中运行，保留调用者的环境。任一检查失败即停。
(
  unset ILOOP_SMOKE_REPO || exit 1
  git diff --check || exit 1
  for script in scripts/*.sh test/*.sh; do
    bash -n "$script" || exit 1
  done
  for suite in test/*-invariants.sh; do
    bash "$suite" || exit 1
  done
)
```

离线套件使用临时仓库和模拟 CLI。[真实冒烟套件](../test/iloop-live-smoke-invariants.sh) 仍会检查跳过与失败的区别，随后输出 `SKIP live smoke`。退出码为零只说明本地检查通过。另按 `test/*.md` 走查协议场景，单独记录独立 Agent 端到端测试是否执行。

### 单独检查 Issue 目标与标签响应

[目标检查套件](../test/iloop-issue-target-clear-invariants.sh)把[同一份 Python 模拟器](../test/fixtures/issue_target_cli.py)复制为临时的 `gh`、`glab`、`tea`。在仓库根目录直接传入工具名和参数，即可查看模拟输出，无需登录或准备状态文件。以下命令只在本地运行。

```bash
python3 test/fixtures/issue_target_cli.py tea issues 42 --output json --fields index,url
MODE=wrong-kind python3 test/fixtures/issue_target_cli.py tea issues 42 --output json --fields index,url
python3 test/fixtures/issue_target_cli.py tea issues 42 --output json --fields labels
bash test/iloop-issue-target-clear-invariants.sh
```

第一条应返回 `index` 为 `"42"`、`url` 以 `/issues/42` 结尾的对象。第二条故意省略 `index`，第三条返回空标签数组。还可用 `MODE=wrong-number` 模拟编号不符，或用 `MODE=extra-row` 返回两行对象。修改响应后运行最后一条，确认正常写入仍能通过，异常目标在写入前就被拒绝。

### 真实平台只读检查

已有 CLI 登录和可读 Issue 时，在项目工作树执行 `./scripts/git-ops.sh smoke read`，看到 `PASS smoke read` 表示已读取样本的详情、评论、目标类型和标签。无需建立沙箱。用 `smoke sandbox check` 查看清理权限提示，`smoke sandbox list` 盘点带标记的沙箱及历史候选。条件、失败判读与创建前检查见[冒烟沙箱](../references/cli-setup.md#冒烟沙箱)。

### 真实平台冒烟与发布

使用自建 GitLab 时请先阅读[复用已有的私有沙箱](../references/cli-setup.md#复用已有的私有沙箱)，用完整项目 URL 指定主机和命名空间。只有已获授权并核实专用沙箱后，才按 [CLI 指南](../references/cli-setup.md#冒烟沙箱) 核对仓库归属与 origin。为单次命令指定沙箱，避免在终端长期导出变量。下例中的 `OWNER/iloop-smoke-SANDBOX` 须换成已核实的沙箱，禁止填写项目仓库。

```bash
ILOOP_SMOKE_REPO=OWNER/iloop-smoke-SANDBOX bash test/iloop-live-smoke-invariants.sh
```

该命令会在沙箱建票、初始化受管标签、修改状态和操作临时标签。检查 `ALL PASS`、测试票关闭与临时标签清理结果。沙箱不可用应报错，出现 `RESIDUE`（已知残留）或 `UNKNOWN`（结果待核实）时对照运行标记和事前快照核查，不能盲目重跑。测试不会删除沙箱仓库。结果仅覆盖实测平台与版本。

发布前按[集成契约](../references/integration.md#稳定发布tag-与-github-release-缺一不可)在最终提交上运行全部 shell 测试，核对版本清单、中英文 README 与 CHANGELOG；不修改既有稳定 tag。

文档对齐时，分别核对以下来源：

- README 的稳定版链接：远端最高稳定 tag 与对应 Release；manifest 的版本字段不等于当前安装版本。
- 中英文 README 均指向 `test/`，不硬编码套件数量（见 #86 和 `test/iloop-buffer-invariants.sh`）。需要数量时按当前提交的 `test/*-invariants.sh` 实测，保留历史 CHANGELOG 和验收报告中的原值。
- 功能介绍、命令入口与目录说明：当前 SKILL、脚本与 references，尤其是阶段思考方法、全局反馈队列和自由标签补建。
- 本地 Markdown 链接与锚点：目标文件和标题存在；历史材料中的旧引用按历史背景解释。

每张票在计划中明确需要同步的行为或无影响依据。开发随变更更新说明，QA 对照最终提交复核。迭代收尾从上次核对的提交或版本起复查共同入口，例如多票先后修改同一命令的参数与示例时，按最终帮助输出核实两种语言的说明。未发布能力写在 CHANGELOG 的 Unreleased 区，标清 README 中的适用范围。

只对齐文档时不必递增版本、移动稳定 tag 或更新本机安装；相关变更随后续明确授权的版本发布分发。

`doctor` 与 `labels init` 面向当前目标仓库的远端，后者会写标签，不属于纯本地卫生检查。doctor 仅检查名称齐全，不能证明标签颜色、描述或更新权限可用。

## 历史材料与仓库卫生

[Issue #1](https://github.com/askdaddy/Git-Issue-Loop-Skill/issues/1) 的 [spec](issues/1/spec.md)、[design](issues/1/design.md)、[plan](issues/1/plan.md) 是早期自举留下的历史记录。保留其当时的行号、14 标签方案、设计备选和验收叙述用于追溯，不把它们改写成当前的 15 标签实现，也不据此推断 Issue 当前状态。

新增阶段文档仍遵循 SKILL.md：远端 Issue 是唯一事实来源，仅在远端不可用时降级写 `docs/issues/<N>/`，恢复后引用本地证据。历史文件的留存不授权新的双写副本。

`test/` 与历史文档是受版本控制的项目资料。临时仓库、测试日志、凭据和安装备份不应混入提交；`.gitignore` 仅屏蔽常见本地产物。安装 staging 位于系统临时目录，旧安装备份位于 `~/.agents/backups/`，均不放入仓库或 Skills 扫描目录。全局纠错队列位于 `~/.agents/iloop-feedback/`，同样是仓库外用户数据，不作为临时文件清理。清理历史证据、分支或 worktree 前须核对归属与交付状态，不批量删除。
