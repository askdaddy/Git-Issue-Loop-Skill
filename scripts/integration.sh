#!/usr/bin/env bash
# Sourced by git-ops.sh. Explicit-role primitives; orchestration stays in protocol.
integration_fail() { log_error "$*"; return 1; }
integration_verified() {
  local labels
  labels="$(raw_issue_labels "$1")" || return 1
  printf '%s\n' "$labels" | grep -Fx 'riper-verified' >/dev/null || integration_fail '集成前必须有 riper-verified。'
}
integration_clean() {
  local changes merge
  changes="$(git status --porcelain)" && [[ -z "$changes" ]] || { integration_fail '工作区不干净或无法读取，停止集成。'; return 1; }
  merge="$(git rev-parse --git-path MERGE_HEAD)" && [[ ! -f "$merge" ]] || { integration_fail '合并状态未确认。'; return 1; }
}
# The only supported delivery target is origin, for both reads and writes.
integration_repo() {
  local repo dest
  repo="$(write_repo)" && dest="$(write_repo --push)" && [[ "$dest" == "$repo" ]] || return 1
  printf '%s\n' "$repo"
}
integration_unchanged() {
  local repo head branch
  repo="$(integration_repo)" && head="$(git rev-parse HEAD)" && branch="$(current_branch)" &&
    [[ "$repo" == "$1" && "$head" == "$2" && "$branch" == "$3" ]]
} 2>/dev/null
integration_ref() {
  local row rc=0
  row="$(git ls-remote --exit-code origin "$1" 2>/dev/null)" || rc=$?
  if [[ "$rc" == 2 ]]; then echo mismatch
  elif [[ "$rc" != 0 || "$row" == *$'\n'* || ! "${row%%$'\t'*}" =~ ^[0-9a-f]{40}$ ]]; then echo unknown
  elif [[ "$row" == "$2"$'\t'"$1" ]]; then echo confirmed
  else echo mismatch
  fi
}
integration_head() {
  local branch="riper/$1" head
  [[ "$(current_branch)" == "$branch" ]] || { integration_fail '必须位于本 Issue 的 riper 分支。'; return 1; }
  integration_clean || return 1
  integration_verified "$1" || return 1
  head="$(git rev-parse HEAD)" && [[ "$head" =~ ^[0-9a-f]{40}$ ]] || return 1
  if [[ "$2" == remote && "$(integration_ref "refs/heads/$branch" "$head")" != confirmed ]]; then
    integration_fail '远端分支与本地已验收 HEAD 不一致或不可读。'; return 1
  fi
  printf '%s\n' "$head"
}

# Internal, bounded, machine-readable projection only. A saturated page
# never establishes uniqueness. gh follows pages to --limit, glab needs a
# separate page check even if the server caps its response below 100.
integration_pr_read() {
  local plat="$1" repo="$2" base="$3" branch="$4" id="$5" fields row query page next
  case "$plat" in
    gh)
      fields=number,url,state,baseRefName,headRefName,headRefOid,isCrossRepository
      row='[.number,.url,.state,.baseRefName,.headRefName,.headRefOid,
        (if (.isCrossRepository|type) == "boolean" then (.isCrossRepository|not) else null end),"END"] | @tsv'
      ;;
    glab)
      row='[.iid,.web_url,.state,.target_branch,.source_branch,.sha,
        (if (.source_project_id|type) == "number" and (.target_project_id|type) == "number"
          and .source_project_id > 0 and .target_project_id > 0
          then .source_project_id == .target_project_id else null end),"END"] | @tsv'
      ;;
    tea)
      # tea 0.16 exposes base-commit but no PR head SHA. Never substitute
      # a branch tip or base SHA. Keep the result unknown for manual review.
      if [[ -n "$id" ]]; then
        tea_cmd pulls "$id" --output json --fields index,state,url,head,base >/dev/null
      else
        tea_cmd pulls list --state all --limit 100 --output json --fields index,state,url,head,base >/dev/null
      fi
      return 1
      ;;
  esac
  if [[ -n "$id" ]]; then
    case "$plat" in
      gh) gh pr view "$id" --repo "$repo" --json "$fields" --jq "$row" ;;
      glab) glab mr view "$id" --repo "https://$repo" --output json --jq "$row" ;;
    esac
    return
  fi
  query='if type != "array" then empty elif length == 0 then "EMPTY"
    elif length == 1 then (.[0] | '"$row"') else "AMBIGUOUS" end'
  case "$plat" in
    gh) gh pr list --state all --head "$branch" --base "$base" --limit 100 --repo "$repo" --json "$fields" --jq "$query" ;;
    glab)
      set -- mr list --all --source-branch "$branch" --target-branch "$base" --per-page 100 --repo "https://$repo" --output json --jq "$query"
      page="$(glab "$@" --page 1)" || return 1
      next="$(glab "$@" --page 2)" && [[ "$next" == EMPTY ]] || return 1
      printf '%s\n' "$page"
      ;;
  esac
}

# Prefer a canonical create URL. Wrong or contradictory receipts cannot
# be rescued by an unrelated search result. Never forward CLI text.
integration_pr_verify() {
  local plat="$1" repo="$2" base="$3" branch="$4" sha="$5" receipt="$6"
  local prefix open line id="" row n url state target source oid same end
  case "$plat" in
    gh) prefix="https://$repo/pull/"; open=OPEN ;;
    glab) prefix="https://$repo/-/merge_requests/"; open=opened ;;
    tea) prefix="https://$repo/pulls/"; open=open ;;
  esac
  while IFS= read -r line; do
    case "$line" in
      "$prefix"*)
        n="${line#"$prefix"}"
        [[ "$n" =~ ^[1-9][0-9]*$ && ( -z "$id" || "$n" == "$id" ) ]] || return 1
        id="$n"
        ;;
      *://*) verification=mismatch; return 1 ;;
    esac
  done <<< "$receipt"
  while :; do
    [[ -z "$id" ]] || _ILOOP_EVT_PR="$id"
    row="$(integration_pr_read "$plat" "$repo" "$base" "$branch" "$id" 2>/dev/null)" || return 1
    if [[ -z "$id" && "$row" == EMPTY ]]; then verification=mismatch; return 1; fi
    [[ "$row" != *$'\n'* && "$row" != *$'\t\t'* ]] || return 1
    IFS=$'\t' read -r n url state target source oid same end <<< "$row"
    [[ "$n" =~ ^[1-9][0-9]*$ && "$oid" =~ ^[0-9a-f]{40}$ && "$same" =~ ^(true|false)$ && "$end" == END ]] || return 1
    if [[ "$url" != "$prefix$n" || "$state" != "$open" || "$target" != "$base" || "$source" != "$branch" ||
          "$oid" != "$sha" || "$same" != true || ( -n "$id" && "$n" != "$id" ) ]]; then
      verification=mismatch; return 1
    fi
    [[ -z "$id" ]] || break
    id="$n" # One complete candidate. Require a fresh numbered detail too.
  done
  integration_unchanged "$repo" "$sha" "$branch" || return 1
  verification=confirmed
  printf '%s\n' "$prefix$id"
}
# Preserve trailing newlines and the CLI exit code. Neither an empty page
# nor a displayed row proves a complete, matching PR search (notably tea).
integration_read() {
  local kind="$1" output rc=0
  shift
  if [[ "$_ILOOP_EVT_VERSION" == 1 ]]; then "$@"; return; fi
  output="$("$@" && printf . || { rc=$?; printf .; exit "$rc"; })" || rc=$?
  output="${output%.}"
  printf '%s' "$output"
  if [[ "$rc" != 0 ]]; then
    _iloop_evt_mark failed unknown query-failed none
  elif [[ -z "$output" ]]; then
    _iloop_evt_mark success unknown empty none
  elif [[ "$kind" == pr-view ]]; then
    _iloop_evt_mark success unknown read none
  else
    _iloop_evt_mark success unknown rows none
  fi
  return "$rc"
}

cmd_integration() {
  local action="${1:-}"; [[ $# -gt 0 ]] || usage; shift
  case "$action" in
    push|pr-list|pr-create) _iloop_evt_v2 "integration.$action" "${1:-}" ;;
    pr-view) _iloop_evt_v2 integration.pr-view "$_ILOOP_CTX_ISSUE" "${1:-}" ;;
  esac
  # New write-capable commands never inherit the legacy missing-role bypass.
  case "$action:${ROLE}" in
    pr-view:planner|pr-view:developer|local:developer|push:reviewer|pr-list:reviewer|pr-view:reviewer|pr-create:reviewer|release-view:reviewer|release-create:reviewer) ;;
    *) _iloop_evt_mark denied ROLE-001 permission-denied none; integration_fail '集成动作需要显式角色：pr-view=planner/developer/reviewer，local=developer，其余=reviewer。'; return 1 ;;
  esac
  local num branch db plat sha remote_sha tag notes base repo receipt rc=0 verification=unknown
  if [[ "$action" == push || "$action" == pr-create ]]; then
    repo="$(integration_repo 2>/dev/null)" || { integration_fail '无法确认唯一、一致的 origin 仓库。'; return 1; }
  fi
  case "$action" in
    push)
      [[ $# -eq 1 ]] && valid_issue_num "$1" || usage
      num="$1"; branch="riper/$num"
      sha="$(integration_head "$num" local)" || return 1
      integration_unchanged "$repo" "$sha" "$branch" || { integration_fail '推送前仓库或 HEAD 已变化。'; return 1; }
      git push origin "$sha:refs/heads/$branch" >/dev/null 2>&1 || rc=$?
      verification="$(integration_ref "refs/heads/$branch" "$sha")"
      integration_unchanged "$repo" "$sha" "$branch" || verification=unknown
      write_finish "$rc" "$verification"
      ;;
    local)
      [[ $# -eq 2 ]] && valid_issue_num "$1" || usage
      num="$1"; branch="$2"; db="$(default_branch)" || return 1
      [[ "$branch" != "$db" && "$branch" != "riper/$num" && "$(current_branch)" == "$branch" ]] || { integration_fail '降级要求显式非默认目标分支，且 cwd 已在该分支。'; return 1; }
      is_linked_worktree || { integration_fail '本地降级只允许独立 linked worktree。'; return 1; }
      integration_clean || return 1
      integration_verified "$num" || return 1
      git show-ref --verify --quiet "refs/heads/riper/$num" || return 1
      if ! git merge --no-ff --no-edit "refs/heads/riper/$num"; then
        log_error '本地合并失败；保留现场，不自动解冲。冲突路径（为空则可能不是冲突）：'
        git diff --name-only --diff-filter=U >&2
        return 1
      fi
      log_info '仅本地合并；Issue 保持 open，不满足上游交付或清理条件。'
      ;;
    pr-list|pr-view|pr-create)
      base=""
      case "$action" in
        pr-list)
          if [[ $# -eq 3 && "$2" == "--base" && -n "$3" ]]; then base="$3"; set -- "$1"; fi
          [[ $# -eq 1 ]] && valid_issue_num "$1" || usage
          ;;
        pr-view) [[ $# -eq 1 && "$1" =~ ^[1-9][0-9]*$ ]] || usage ;;
        pr-create)
          if [[ $# -eq 5 && "$4" == "--base" && -n "$5" ]]; then base="$5"; set -- "$1" "$2" "$3"; fi
          [[ $# -eq 3 ]] && valid_issue_num "$1" && [[ -n "$2" && -f "$3" ]] || usage
          ;;
      esac
      plat="$(detect_platform)" || return 1; require_cli "$plat"
      if [[ "$action" == pr-view ]]; then
        case "$plat" in gh) integration_read "$action" gh pr view "$1" --json url,state,baseRefName,headRefName,headRefOid,number,title,body,comments,reviews,author,baseRefOid,headRepository,headRepositoryOwner,isCrossRepository,maintainerCanModify,closingIssuesReferences,updatedAt ;; glab) integration_read "$action" glab mr view "$1" ;; tea) integration_read "$action" tea_cmd pulls "$1" ;; esac
        return
      fi
      num="$1"; branch="riper/$num"
      if [[ -n "$base" ]]; then
        base="${base#origin/}"
        [[ "$base" != "$branch" ]] || { integration_fail "PR base 不能等于源分支 ${branch}。"; return 1; }
        git check-ref-format --branch "$base" >/dev/null 2>&1 || { integration_fail '非法 base 分支。'; return 1; }
        remote_sha="$(git ls-remote --exit-code origin "refs/heads/${base}" 2>/dev/null)" || { integration_fail 'base 分支不在 origin 上，或远端不可达。'; return 1; }
        [[ "${remote_sha%%$'\t'*}" =~ ^[0-9a-f]{40}$ && "${remote_sha#*$'\t'}" == "refs/heads/${base}" ]] || { integration_fail '无法确认 origin 上的 base 分支。'; return 1; }
      else
        base="$(default_branch)" || return 1
      fi
      db="$base"
      if [[ "$action" == pr-list ]]; then
        # Human checks all pages and matches base/head; no JSON-parser dependency.
        case "$plat" in
          gh) integration_read "$action" gh pr list --state all --head "$branch" --base "$db" --limit 100 ;;
          glab) integration_read "$action" glab mr list --all --source-branch "$branch" --target-branch "$db" --per-page 100 ;;
          tea) integration_read "$action" tea_cmd pulls list --state all --fields index,state,url,head,base --limit 100 ;;
        esac
      else
        [[ "$db" != "$branch" ]] || { integration_fail 'PR base 不能等于源分支。'; return 1; }
        sha="$(integration_head "$num" remote)" || return 1
        integration_unchanged "$repo" "$sha" "$branch" || { integration_fail '创建前仓库或 HEAD 已变化。'; return 1; }
        case "$plat" in
          gh) receipt="$(gh pr create --head "$branch" --base "$db" --title "$2" --body-file "$3" --repo "$repo" 2>/dev/null)" || rc=$? ;;
          glab) receipt="$(glab mr create --source-branch "$branch" --target-branch "$db" --title "$2" --description-file "$3" --yes --repo "https://$repo" 2>/dev/null)" || rc=$? ;;
          tea) receipt="$(tea_cmd pulls create --head "$branch" --base "$db" --title "$2" --description-file "$3" 2>/dev/null)" || rc=$? ;;
        esac
        integration_pr_verify "$plat" "$repo" "$db" "$branch" "$sha" "$receipt" || :
        write_finish "$rc" "$verification"
      fi
      ;;
    release-view|release-create)
      [[ $# -ge 1 && "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || usage
      tag="$1"; plat="$(detect_platform)" || return 1
      [[ "$plat" == gh ]] || { integration_fail 'GitHub Release 仅支持 gh，其他平台停止。'; return 1; }
      require_cli gh
      if [[ "$action" == release-view ]]; then
        [[ $# -eq 1 ]] || usage
        gh release view "$tag"; return
      fi
      [[ $# -eq 2 && "$2" =~ ^[0-9a-f]{40}$ ]] || usage
      sha="$2"; integration_clean || return 1
      [[ "$(git rev-parse HEAD)" == "$sha" ]] || { integration_fail 'HEAD 与发布 SHA 不一致。'; return 1; }
      db="$(default_branch)" || return 1
      remote_sha="$(git ls-remote --exit-code origin "refs/heads/$db")" || return 1
      [[ "${remote_sha%%[[:space:]]*}" == "$sha" ]] || { integration_fail '默认上游不等于发布 SHA。'; return 1; }
      # Both exact tag and peeled tag are queried: annotated tags are rejected.
      remote_sha="$(git ls-remote --exit-code origin "refs/tags/$tag" "refs/tags/$tag^{}")" || return 1
      [[ "$remote_sha" == "$sha"$'\t'"refs/tags/$tag" ]] || { integration_fail '远端需存在匹配 SHA 的 lightweight tag。'; return 1; }
      [[ -f CHANGELOG.md ]] || { integration_fail '缺 CHANGELOG.md。'; return 1; }
      notes="$(awk -v heading="## [${tag#v}]" 'index($0,heading)==1 {found=1; next} found && /^## / {exit} found {print}' CHANGELOG.md)"
      [[ -n "${notes//[[:space:]]/}" ]] || { integration_fail 'CHANGELOG 无对应非空版本段。'; return 1; }
      # gh create is a single attempt: an existing Release is not edited/replaced.
      local notes_file
      notes_file="$(mktemp)" || return 1
      printf '%s\n' "$notes" > "$notes_file"
      gh release create "$tag" --verify-tag --target "$db" --title "$tag" --notes-file "$notes_file" || rc=$?
      rm -f "$notes_file"
      [[ "$rc" -eq 0 ]] || { log_error 'Release 未确认创建，保留 tag；先 release-view 回读再决定恢复。'; return "$rc"; }
      gh release view "$tag"
      ;;
    *) usage ;;
  esac
}
