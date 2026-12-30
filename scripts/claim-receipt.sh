#!/usr/bin/env bash
# Sourced by git-ops.sh. Receipts are task-local cross-checks, not authority.
# No durable cache. Never infer ownership from the last comment alone.

claim_snapshot() {
  local num="$1" repo="${2:-}" plat meta rows fields=index,comments
  plat="$(detect_platform)" || return 1
  if [[ "$plat" != tea ]]; then
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/summary.sh"
    summary_snapshot "$num" "$repo"
    return
  fi
  if [[ -n "$repo" ]]; then fields=index,url,comments; fi
  meta="$(tea_cmd issues "$num" --output json --fields "$fields")" || return 1
  rows="$(tea_cmd comments list "$num" --output json --limit 100)" || return 1
  tea_project meta "$num" "$repo" <<< "$meta" || return 1
  tea_project notes <<< "$rows" || return 1
  echo END
}

# Read the same complete, counted projection for ordinary comments and audits.
# A mismatch needs a trustworthy identity and a complete set. Missing identity,
# conflicting claims, unreadable pages or ambiguous records are unknown.
comment_record() {
  local action="$1" num="$2" repo="$3" key="$4" expected="${5:-}" snapshot
  snapshot="$(claim_snapshot "$num" "$repo")" || return 1
  if [[ "$action" == comment ]]; then
    [[ "$key" =~ ^[1-9][0-9]*$ ]] || return 1
    # The legacy tea projection leaves non-newline JSON escapes opaque.
    if [[ "$(detect_platform)" == tea && "$expected" == *'\'* ]]; then return 1; fi
  else
    [[ "$key" =~ ^c-[0-9a-f]{32}$ ]] || return 1
  fi
  { printf '%s\n' "$expected" | sed 's/^/B/'; printf '%s\n' "$snapshot"; } |
    LC_ALL=C awk -v num="$num" -v key="$key" -v action="$action" '
    function stop() {bad=1; exit 1}
    function later(x,y) {
      if (length(x)!=length(y)) return length(x)>length(y)
      return ("x" x) > ("x" y)
    }
    function finish() {
      if (!id) return
      if (!lines) stop()
      if (action=="comment") {
        if (("x" id)==("x" key) && body==want) match_id=id
      } else if (index(first,"RIPER 释放")==1) {
        if (action=="release" && token=="- 认领号：" key) {
          if (released || copies!=1) stop()
          released=id; release_text=body
        } else if (later(id,closed)) closed=id
      } else if (index(first,"RIPER 认领")==1) {
        if (token=="- 认领号：" key) {
          if (found || copies!=1) stop()
          found=id; text=body
          if (action!="claim" && first!=("RIPER 认领：Issue #" num)) stop()
        } else if (later(id,other)) other=id
      }
      lines=copies=0; body=first=token=""
    }
    ended {stop()}
    /^B/ && !started {sub(/\r$/,""); want=want substr($0,2) "\n"; next}
    /^N[0-9]+$/ && !started {total=substr($0,2); started=1; next}
    /^C[1-9][0-9]*$/ && started {
      finish(); id=substr($0,2); if (seen["x" id]++) stop()
      count++; next
    }
    /^B/ && id {
      sub(/\r$/,""); s=substr($0,2)
      if (++lines==1) first=s
      if (index(s,"- 认领号：")==1) {copies++; token=s}
      body=body s "\n"; next
    }
    /^END$/ && started {finish(); ended=1; next}
    {stop()}
    END {
      if (bad || !ended || count+0!=total) exit 1
      if (action=="comment") {print match_id ? "confirmed" : "mismatch"; exit}
      # IDs are ordered independently of the platform pagination direction.
      # Verify the new release itself without losing its original binding.
      if (later(other,closed) || (found && !later(found,closed))) exit 1
      if (action=="release" && (!found || (released && !later(released,found)))) exit 1
      if (!found || (action=="claim" && text!=want) ||
          (action=="release" && (!released || release_text!=want))) {
        print "mismatch"; exit
      }
      printf "%s\n%s",found,text
    }'
}

# Preserve the v1 binding for existing task-local receipts. This checksum is
# local only. No raw remote, path or identity goes on the wire.
claim_reference() {
  local num="$1" token="$2" record="$3" remote sum
  [[ "$token" =~ ^c-[0-9a-f]{32}$ && "$record" == *$'\n'* ]] || return 1
  [[ "$_ILOOP_CTX_ISSUE" == unknown || "$_ILOOP_CTX_ISSUE" == "$num" ]] || return 1
  remote="$(git remote get-url origin)" || return 1
  remote="${remote%%[?#]*}"
  remote="${remote##*@}"
  [[ -n "$remote" && "$remote" != /* ]] || return 1
  sum="$(printf '%s\n' "$remote" "$num" "$record" | git hash-object --stdin)" || return 1
  [[ "$sum" =~ ^[0-9a-f]{40}$ || "$sum" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf 'v1:%s:%s:%s\n' "$num" "$token" "$sum"
}

# Only an explicit, separate private channel can receive the actual receipt.
# A broken pipe must not kill the process or fall back to normal output.
claim_deliver() {
  [[ "${ILOOP_CLAIM_FD:-}" == 4 && ! -t 4 &&
     ! /dev/fd/4 -ef /dev/fd/1 && ! /dev/fd/4 -ef /dev/fd/2 &&
     ! /dev/fd/4 -ef /dev/fd/3 ]] || return 1
  (printf '%s\n' "$1" >&4) >/dev/null 2>&1
}
