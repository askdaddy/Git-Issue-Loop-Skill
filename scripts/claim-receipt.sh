#!/usr/bin/env bash
# Sourced by git-ops.sh. Receipts are task-local cross-checks, not authority.
# No durable cache. Never infer ownership from the last comment alone.

claim_snapshot() {
  local num="$1" plat meta rows
  plat="$(detect_platform)" || return 1
  if [[ "$plat" != tea ]]; then
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/summary.sh"
    summary_snapshot "$num"
    return
  fi
  meta="$(tea_cmd issues "$num" --output json --fields index,comments)" || return 1
  rows="$(tea_cmd comments list "$num" --output json --limit 100)" || return 1
  tea_project meta "$num" <<< "$meta" || return 1
  tea_project notes <<< "$rows" || return 1
  echo END
}

# Require the exact generated record in a complete, unambiguous snapshot.
# Stable numeric IDs give the same chronology for ascending and descending
# pages. A later release (even one with unknown linkage) retires the receipt.
claim_record() {
  local snapshot
  snapshot="$(claim_snapshot "$1")" || return 1
  LC_ALL=C awk -v num="$1" -v token="$2" '
    function stop() {bad=1; exit 1}
    function later(x,y) {
      if (length(x)!=length(y)) return length(x)>length(y)
      return ("x" x) > ("x" y)
    }
    function finish() {
      if (!id) return
      if (index(first,"RIPER 释放")==1) {
        if (later(id,closed)) closed=id
      } else if (index(first,"RIPER 认领")==1) {
        if (key=="- 认领号：" token) {
          if (found || first!=("RIPER 认领：Issue #" num) || copies!=1) stop()
          found=id; text=body
        } else if (later(id,other)) other=id
      }
      lines=copies=0; body=first=key=""
    }
    ended {stop()}
    NR==1 && /^N[0-9]+$/ {total=substr($0,2); next}
    /^C[1-9][0-9]*$/ && NR>1 {
      finish(); id=substr($0,2); if (seen[id]++) stop()
      count++; next
    }
    /^B/ && id {
      sub(/\r$/,""); s=substr($0,2)
      if (++lines==1) first=s
      if (index(s,"- 认领号：")==1) {copies++; key=s}
      body=body s "\n"; next
    }
    /^END$/ {finish(); ended=1; next}
    {stop()}
    END {
      if (bad || !ended || count!=total || !found || !later(found,closed) || later(other,closed)) exit 1
      printf "%s\n%s",found,text
    }' <<< "$snapshot"
}

# Bind this one random claim to the observed repository, comment and body.
# This checksum is local only. No raw remote, path or identity goes on the wire.
claim_reference() {
  local num="$1" token="$2" expected="${3:-}" record remote sum
  [[ "$token" =~ ^c-[0-9a-f]{32}$ ]] || return 1
  [[ "$_ILOOP_CTX_ISSUE" == unknown || "$_ILOOP_CTX_ISSUE" == "$num" ]] || return 1
  record="$(claim_record "$num" "$token")" || return 1
  if [[ -n "$expected" && "${record#*$'\n'}" != "$expected" ]]; then return 1; fi
  remote="$(git remote -v | awk '/\(fetch\)/ && !seen++ {print $2}')" || return 1
  remote="${remote%%[?#]*}"
  remote="${remote##*@}"
  [[ -n "$remote" && "$remote" != /* ]] || return 1
  sum="$(printf '%s\n' "$remote" "$num" "$record" | git hash-object --stdin)" || return 1
  [[ "$sum" =~ ^[0-9a-f]{40}$ || "$sum" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf 'v1:%s:%s:%s\n' "$num" "$token" "$sum"
}
