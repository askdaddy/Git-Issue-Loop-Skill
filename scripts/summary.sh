#!/usr/bin/env bash
# Sourced by run.sh (render only) and git-ops.sh (authorized publication).
summary_render() {
  local node="$1" body="$2"
  [[ "$node" =~ ^[1-9][0-9]*$ && "$body" =~ [^[:space:]] ]] || return 2
  [[ "$body" != *'<!-- iloop-summary '* ]] || return 2
  printf '<!-- iloop-summary run_id=%s node=%s -->\n%s\n' "$_ILOOP_CTX_RUN" "$node" "$body"
  if [[ "$node" == 1 && "$_ILOOP_CTX_PREV" != unknown ]]; then
    printf '\nprevious_run_id=%s\n' "$_ILOOP_CTX_PREV"
  fi
}

# A plain issue get --strict checks command status but does not provide
# trustworthy comment boundaries. Project each raw body line with a prefix
# inside the CLI so no issue text can inject a header, ID or end-of-list.
summary_snapshot() {
  local num="$1" repo="${2:-}" plat meta count projection guard=true
  plat="$(detect_platform)" || return 1
  projection='
    if (.id|type) != "string" or (.body|type) != "string" then error("missing comment fields")
    else "C"+.id, (.body | split("\n")[] | "B"+.) end'
  case "$plat" in
    gh)
      if [[ -n "$repo" ]]; then guard=".url==\"https://$repo/issues/$num\""; fi
      meta="$(gh issue view "$num")" || return 1
      count="$(LC_ALL=C awk -v issue="$num" '
        /^--$/ {done=1; exit}
        /^number:[ \t]/ {n++; num=$2}
        /^comments:[ \t]/ {c++; count=$2}
        END {if (!done || n!=1 || c!=1 || num!=issue || count!~/^[0-9]+$/) exit 1; print count}
      ' <<< "$meta")" || return 1
      gh issue view "$num" --json number,url,comments --jq '
        .url as $url |
        if ('"$guard"') and .number=='"$num"' and ($url|endswith("/issues/'"$num"'")) and
           (.comments|type)=="array" and (.comments|length)=='"$count"' then
          "N'"$count"'", (.comments[] |
            if (.url|startswith($url+"#issuecomment-")) then
              {id:(.url | ltrimstr($url+"#issuecomment-")),body:.body}
            else error("wrong issue") end | '"$projection"'), "END"
        else error("incomplete comments") end'
      ;;
    glab)
      if [[ -n "$repo" ]]; then
        guard="(.web_url|rtrimstr(\"/\")) as \$url | (\$url==\"https://$repo/-/issues/$num\" or \$url==\"https://$repo/-/work_items/$num\")"
      fi
      glab issue view "$num" --comments --per-page 100 --output json --jq '
        if ('"$guard"') and .iid=='"$num"' and (.notes|type)=="array" and (.user_notes_count|type)=="number" then
          "N"+(.user_notes_count|tostring), (.notes[] | select(.system==false) |
            {id:(.id|tostring),body:.body} | '"$projection"'), "END"
        else error("incomplete comments") end'
      ;;
    # No native structured projection with count + lossless raw bodies
    # established on tea. Do not use the issue body or a human table.
    *) return 1 ;;
  esac
}

# Print a real comment ID or "absent" only for a complete snapshot.
# Compare the body without the marker, CRLF and surrounding empty lines.
summary_find() {
  local snapshot
  snapshot="$(summary_snapshot "$1" 2>/dev/null)" || return 1
  { printf '%s\n' "$2" | sed 's/^/B/'; printf '%s\n' "$snapshot"; } |
    LC_ALL=C awk -v marker="${2%%$'\n'*}" '
      function stop() {invalid=1; exit 1}
      function finish() {
        if (!id) {want=body; if (hits!=1 || want=="") stop()}
        else if (hits) {
          if (hits!=1 || found || body!=want) stop()
          found=id
        }
        body=blank=fence=""; hits=0
      }
      function line(s, f) {
        sub(/\r$/, "", s)
        if (fence!="") {
          if (match(s,/^ ? ? ?(```+|~~~+)[ \t]*$/)) {
            f=s; gsub(/[ \t]/,"",f)
            if (index(f,fence)==1) fence=""
          }
        } else if (match(s,/^ ? ? ?(```+|~~~+)/)) {
          fence=substr(s,1,RLENGTH); sub(/^ +/,"",fence)
        } else if (s==marker) {hits++; return}
        if (s=="") {if (body!="") blank=blank "\n"; return}
        body=body blank s "\n"; blank=""
      }
      ended {stop()}
      /^B/ {if (started && !id) stop(); line(substr($0,2)); next}
      /^N[0-9]+$/ && !started {finish(); started=1; total=substr($0,2); next}
      /^C[1-9][0-9]*$/ && started {
        if (id) finish()
        id=substr($0,2); if (seen[id]++) stop()
        count++; next
      }
      /^END$/ && started {if (id) finish(); ended=1; next}
      {stop()}
      END {if (invalid || !ended || count+0!=total) exit 1; print found ? found : "absent"}'
}

cmd_issue_summary() {
  local num="$1" node="$2" body="$3" mode="${4:-}" message match rc=0
  [[ "$_ILOOP_CTX_ISSUE" == "$num" && "$num" != unknown && "$_ILOOP_CTX_RUN" != unknown ]] || return 2
  message="$(summary_render "$node" "$body")" || return 2
  check_permission comment
  require_issue_target "$num" || return 1
  _iloop_evt_mark failed unknown lookup-uncertain none
  match="$(summary_find "$num" "$message")" || { log_error '摘要读取不完整或同键冲突，停止写入。'; return 1; }
  if [[ "$match" != absent ]]; then
    _iloop_evt_mark success unknown reused none
  elif [[ "$mode" == --recover ]]; then
    log_error '未确认原回执。仅回读，不重发。'
    return 1
  else
    _iloop_evt_mark failed unknown receipt-uncertain unknown
    raw_comment_once "$num" "$message" >/dev/null 2>&1 || rc=$?
    _ILOOP_EVT_WRITE_RC="$rc"
    if ! match="$(summary_find "$num" "$message")" || [[ "$match" == absent ]]; then
      log_error '未确认摘要。保留原节点，仅用 --recover 核对，勿重发。'
      if [[ "$rc" != 0 ]]; then return "$rc"; fi
      return 1
    fi
    if [[ "$rc" == 0 ]]; then _iloop_evt_mark success unknown published remote-write
    else _iloop_evt_mark success unknown recovered unknown
    fi
  fi
  _ILOOP_EVT_VERIFICATION=confirmed
  printf 'comment_id=%s\n' "$match"
}
