#!/usr/bin/env bash
# ============================================================================
# runtime-events.sh —— iloop.runtime.v1 / v2 结构化运行事件（opt-in，FD3 NDJSON）
#
# 契约见 references/runtime-output.md。本文件由 git-ops.sh 显式 source，
# 自身不产生任何顶层副作用。
#
# 启用方式（默认完全关闭）：
#   调用者预先打开 fd3，并设置 ILOOP_EVENTS_FD=3：
#     exec 3>events.ndjson
#     ILOOP_EVENTS_FD=3 ./scripts/git-ops.sh --role developer issue status 42 riper-execute
#
# 首版覆盖：issue priority / issue status / issue comment / guard。
# 约束：
#   - 每个进程最多一条完成事件；
#   - 只写 fd3，不写日志文件、不联网、不采集参数正文/路径/URL；
#   - 观测失败不得改变 stdout / stderr / 原退出码，不得重放远端写入；
#   - 未知保持 unknown，禁止猜测；
#   - Bash 3.2 / Windows Git Bash 兼容（indexed arrays only，无 associative array）。
# ============================================================================

_ILOOP_EVT_ACTIVE=0
_ILOOP_EVT_EMITTED=0
_ILOOP_EVT_ACTION="unknown"
_ILOOP_EVT_ISSUE="unknown"
_ILOOP_EVT_ROLE="unknown"
_ILOOP_EVT_RESULT="failed"
_ILOOP_EVT_RULE="unknown"
_ILOOP_EVT_CHECKPOINT="requested"
_ILOOP_EVT_SIDE_EFFECTS="none"
_ILOOP_EVT_START=""
_ILOOP_EVT_RUN_ID="unknown"
_ILOOP_EVT_SKILL_TAG="unknown"
_ILOOP_EVT_SKILL_SHA="unknown"
_ILOOP_EVT_TARGET=unknown
_ILOOP_EVT_VERIFICATION=unknown
_ILOOP_EVT_OBSERVED=unknown
_ILOOP_EVT_PR=unknown
_ILOOP_EVT_NODE=unknown
_ILOOP_EVT_WRITE_RC=unknown
_ILOOP_EVT_AUDIT_RC=unknown
_ILOOP_EVT_AUDIT=unknown
_ILOOP_EVT_REF=unknown

# Local binding only. Linked worktrees share a common directory, independent
# clones do not. Never put this fingerprint (or its inputs) in an event.
_iloop_repo_key() {
  local common origin key
  common="$(git rev-parse --git-common-dir)" || return 1
  common="$(CDPATH= cd -P -- "$common" && pwd -P)" || return 1
  origin="$(git remote get-url --all origin)" || origin=""
  key="$(printf '%s\0%s' "$common" "$origin" | git hash-object --stdin)" || return 1
  [[ "$key" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
  printf '%s\n' "$key"
} 2>/dev/null

# Carrier revision and event schema are independent. Only validated
# components can be used for correlation. This is not an authorization token.
_iloop_context() {
  local value="$1" repo
  _ILOOP_CTX_ISSUE=unknown
  _ILOOP_CTX_RUN=unknown
  _ILOOP_CTX_PREV=unknown
  if [[ "$value" == v3:* ]]; then
    repo="$(_iloop_repo_key)" || return 0
    [[ "${value##*:}" == "$repo" ]] || return 0
    value="${value%:*}"
    value="v2:${value#v3:}"
  fi
  if [[ "$value" =~ ^v2:([1-9][0-9]*|unknown):(r-[0-9a-f]{32}|unknown):(r-[0-9a-f]{32}|unknown)$ ]]; then
    _ILOOP_CTX_ISSUE="${BASH_REMATCH[1]}"
    _ILOOP_CTX_RUN="${BASH_REMATCH[2]}"
    _ILOOP_CTX_PREV="${BASH_REMATCH[3]}"
    if [[ "$_ILOOP_CTX_RUN" == "$_ILOOP_CTX_PREV" || "$_ILOOP_CTX_ISSUE" == unknown ]]; then
      _ILOOP_CTX_PREV=unknown
    fi
  fi
}

_ILOOP_EVT_VERSION=1
if [[ -n "${ILOOP_CONTEXT+x}" ]]; then
  _ILOOP_EVT_VERSION=2
fi
_iloop_context "${ILOOP_CONTEXT:-}"

# 把自由值收敛为固定白名单字符；不符合的一律 unknown（脱敏兜底）。
_iloop_evt_safe() {
  case "${1:-}" in
    '')                 printf '%s' 'unknown' ;;
    *[!A-Za-z0-9._:-]*) printf '%s' 'unknown' ;;
    *)                  printf '%s' "$1" ;;
  esac
}

# 128-bit 随机十六进制（32 字符）；生成失败输出空串并由调用方置 unknown。
_iloop_evt_rand_hex() {
  local hex=""
  hex="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')" || return 1
  case "${hex}" in
    *[!0-9a-f]*) return 1 ;;
  esac
  [[ ${#hex} -eq 32 ]] || return 1
  printf '%s\n' "${hex}"
}

# Skill tag/SHA 只读本地 git 元数据；非 git 安装或字段不合规时保持 unknown。
_iloop_evt_skill_meta() {
  local root tag sha
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd 2>/dev/null)" || return 0
  [[ -e "${root}/.git" ]] || return 0

  tag="$(git -C "${root}" describe --tags --exact-match HEAD 2>/dev/null)" || tag=""
  case "${tag}" in
    v[0-9]*.[0-9]*.[0-9]*) _ILOOP_EVT_SKILL_TAG="$(_iloop_evt_safe "${tag}")" ;;
  esac

  if [[ "$_ILOOP_EVT_VERSION" == 2 && ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    _ILOOP_EVT_SKILL_TAG=unknown
  fi
  sha="$(git -C "${root}" rev-parse HEAD 2>/dev/null)" || sha=""
  case "${sha}" in
    *[!0-9a-f]*) sha="" ;;
  esac
  if [[ ${#sha} -ge 40 && ${#sha} -le 64 ]]; then
    _ILOOP_EVT_SKILL_SHA="${sha}"
  fi
  return 0
}

# 为受覆盖命令启用事件并注册 EXIT trap。
# 用法：_iloop_evt_arm <action> [issue]
_iloop_evt_arm() {
  local action="$1" issue="${2:-}" target="${3:-}" rid=""

  # 仅显式 ILOOP_EVENTS_FD=3 且调用者确实打开了 fd3 时启用。
  [[ "${ILOOP_EVENTS_FD:-}" == "3" ]] || return 0
  ( : >&3 ) 2>/dev/null || return 0

  _ILOOP_EVT_ACTIVE=1
  _ILOOP_EVT_ACTION="$(_iloop_evt_safe "${action}")"

  case "${issue}" in
    ''|*[!0-9]*|0) _ILOOP_EVT_ISSUE="unknown" ;;
    *)              _ILOOP_EVT_ISSUE="${issue}" ;;
  esac

  case "${ROLE:-}" in
    planner|developer|reviewer) _ILOOP_EVT_ROLE="${ROLE}" ;;
    *)                          _ILOOP_EVT_ROLE="unknown" ;;
  esac

  if [[ "$_ILOOP_EVT_VERSION" == 2 ]]; then
    case "$action" in
      issue.priority) if [[ "$target" == none ]] || is_priority_label "$target"; then _ILOOP_EVT_TARGET="$target"; fi ;;
      issue.status) if [[ "$target" == none ]] || is_status_label "$target"; then _ILOOP_EVT_TARGET="$target"; fi ;;
      issue.summary) if [[ "$target" =~ ^[1-9][0-9]*$ ]]; then _ILOOP_EVT_NODE="$target"; fi ;;
      guard) if [[ -z "$issue" ]]; then _ILOOP_EVT_ISSUE="$_ILOOP_CTX_ISSUE"; fi ;;
      integration.pr-view)
        if [[ "$target" =~ ^[1-9][0-9]*$ ]]; then _ILOOP_EVT_PR="$target"; fi
        ;;
    esac
    if [[ "$_ILOOP_CTX_ISSUE" == "$_ILOOP_EVT_ISSUE" || "$_ILOOP_EVT_ISSUE" == unknown || "$_ILOOP_CTX_ISSUE" == unknown ]]; then
      _ILOOP_EVT_RUN_ID="$_ILOOP_CTX_RUN"
    else
      _ILOOP_CTX_PREV=unknown
    fi
  elif [[ -n "${ILOOP_RUN_ID:-}" ]]; then
    # 用户显式传入：不合规即 unknown，绝不回显原值。
    if [[ "${ILOOP_RUN_ID}" =~ ^r-[0-9a-f]{32}$ ]]; then
      _ILOOP_EVT_RUN_ID="${ILOOP_RUN_ID}"
    else
      _ILOOP_EVT_RUN_ID="unknown"
    fi
  else
    rid="$(_iloop_evt_rand_hex)" || rid=""
    if [[ -n "${rid}" ]]; then
      _ILOOP_EVT_RUN_ID="r-${rid}"
    else
      _ILOOP_EVT_RUN_ID="unknown"
    fi
  fi

  _ILOOP_EVT_START="$(date -u +%s 2>/dev/null)" || _ILOOP_EVT_START=""
  trap '_iloop_evt_exit "$?"' EXIT
  return 0
}

_iloop_evt_v2() {
  [[ "$_ILOOP_EVT_VERSION" == 2 ]] || return 0
  _iloop_evt_arm "$@"
}

# Only a completed read can establish the postcondition. Never copy raw labels.
_iloop_evt_family() {
  _ILOOP_EVT_VERIFICATION="$1"
  case "$1" in
    confirmed) _ILOOP_EVT_OBSERVED="$_ILOOP_EVT_TARGET" ;;
    mismatch)
      if [[ -z "$2" ]]; then _ILOOP_EVT_OBSERVED=none
      elif is_priority_label "$2" || is_status_label "$2"; then _ILOOP_EVT_OBSERVED="$2"
      else _ILOOP_EVT_OBSERVED=conflict
      fi ;;
  esac
}

# 在命令路径上标记已观察到的事实。空参数表示不改动该字段。
# 用法：_iloop_evt_mark <result> <rule> <checkpoint> <side_effects>
_iloop_evt_mark() {
  [[ "${_ILOOP_EVT_ACTIVE}" -eq 1 ]] || return 0

  case "${1:-}" in
    success|denied|failed|partial) _ILOOP_EVT_RESULT="$1" ;;
  esac
  [[ -n "${2:-}" ]] && _ILOOP_EVT_RULE="$(_iloop_evt_safe "$2")"
  [[ -n "${3:-}" ]] && _ILOOP_EVT_CHECKPOINT="$(_iloop_evt_safe "$3")"
  case "${4:-}" in
    none|unknown|label-cleanup-only|remote-write) _ILOOP_EVT_SIDE_EFFECTS="$4" ;;
  esac
  return 0
}

# EXIT trap：发出至多一条完成事件。任何失败都被吞掉，不影响原退出码。
_iloop_evt_exit() {
  local rc="${1:-}" now="" ts="unknown" duration="unknown" eid="" rid=""
  local exit_json duration_json

  [[ "${_ILOOP_EVT_ACTIVE}" -eq 1 ]] || return 0
  [[ "${_ILOOP_EVT_EMITTED}" -eq 0 ]] || return 0
  _ILOOP_EVT_EMITTED=1

  case "${rc}" in
    ''|*[!0-9]*) rc="unknown" ;;
  esac

  # 进程正常返回 0 且命令路径未显式标记时，按机械事实记为 success；
  # 这只表示本次受覆盖操作返回成功，不表示阶段完成或验收 PASS。
  if [[ "${_ILOOP_EVT_RESULT}" == "failed" && "${rc}" == "0" ]]; then
    _ILOOP_EVT_RESULT="success"
  fi

  now="$(date -u +%s 2>/dev/null)" || now=""
  ts="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)" || ts="unknown"
  [[ -n "${ts}" ]] || ts="unknown"
  if [[ -n "${_ILOOP_EVT_START}" && -n "${now}" ]]; then
    duration=$(( (now - _ILOOP_EVT_START) * 1000 ))
    [[ "${duration}" -ge 0 ]] || duration="unknown"
  fi

  _iloop_evt_skill_meta

  if [[ "$_ILOOP_EVT_VERSION" == 1 && "${_ILOOP_EVT_RUN_ID}" == "unknown" ]]; then
    rid="$(_iloop_evt_rand_hex)" || rid=""
    # 用户显式传入的非法 run_id 保持 unknown，不因重试而替换成新 ID。
    [[ -z "${ILOOP_RUN_ID:-}" && -n "${rid}" ]] && _ILOOP_EVT_RUN_ID="r-${rid}"
  fi

  eid="$(_iloop_evt_rand_hex)" || eid=""
  [[ -n "${eid}" ]] && eid="e-${eid}" || eid="unknown"

  case "${rc}" in
    unknown) exit_json='"unknown"' ;;
    *)       exit_json="${rc}" ;;
  esac
  case "${duration}" in
    unknown) duration_json='"unknown"' ;;
    *)       duration_json="${duration}" ;;
  esac

  local extra=""
  if [[ "$_ILOOP_EVT_VERSION" == 2 ]]; then
    extra="$(printf ',"previous_run_id":"%s","target":"%s","verification":"%s","observed":"%s","pr":"%s","node":"%s"' \
      "$_ILOOP_CTX_PREV" "$_ILOOP_EVT_TARGET" "$_ILOOP_EVT_VERIFICATION" "$_ILOOP_EVT_OBSERVED" "$_ILOOP_EVT_PR" "$_ILOOP_EVT_NODE")"
    case "$_ILOOP_EVT_ACTION" in
      issue.close|issue.comment|issue.claim.claim|issue.claim.release|integration.push|integration.pr-create)
        # Only exit codes and fixed enums, never provider output or a receipt.
        local primary="$_ILOOP_EVT_WRITE_RC" audit="$_ILOOP_EVT_AUDIT_RC"
        [[ "$primary" =~ ^[0-9]+$ ]] || primary='"unknown"'
        [[ "$audit" =~ ^[0-9]+$ ]] || audit='"unknown"'
        extra+="$(printf ',"write_exit_code":%s,"audit_exit_code":%s,"audit_verification":"%s","claim_ref_state":"%s"' \
          "$primary" "$audit" "$_ILOOP_EVT_AUDIT" "$_ILOOP_EVT_REF")"
        ;;
    esac
  fi

  # 子 shell 隔离写入：fd3 关闭 / 只读 / 管道断开 / 写入失败都只影响该子 shell。
  # 外层 stdout 也指向 /dev/null：某些 shell 在 `>&3` 失败时会把缓冲内容落回原 stdout，
  # 这里确保观测失败绝不污染调用者的标准输出。
  (
    printf '{"schema":"iloop.runtime.v%s","run_id":"%s","event_id":"%s","time":"%s","skill_tag":"%s","skill_sha":"%s","issue":"%s","role":"%s","action":"%s","result":"%s","rule":"%s","exit_code":%s,"duration_ms":%s,"checkpoint":"%s","side_effects":"%s"%s}\n' \
      "$_ILOOP_EVT_VERSION" "${_ILOOP_EVT_RUN_ID}" "${eid}" "${ts}" \
      "${_ILOOP_EVT_SKILL_TAG}" "${_ILOOP_EVT_SKILL_SHA}" \
      "${_ILOOP_EVT_ISSUE}" "${_ILOOP_EVT_ROLE}" "${_ILOOP_EVT_ACTION}" \
      "${_ILOOP_EVT_RESULT}" "${_ILOOP_EVT_RULE}" \
      "${exit_json}" "${duration_json}" \
      "${_ILOOP_EVT_CHECKPOINT}" "${_ILOOP_EVT_SIDE_EFFECTS}" "$extra" >&3
  ) >/dev/null 2>/dev/null || true

  return 0
}
