#!/usr/bin/env bash
# Explicitly managed, local-only task. No discovery by issue, cwd or last run.
set -euo pipefail
here="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
unset ILOOP_CONTEXT ILOOP_RUN_ID ILOOP_EVENTS_FD
source "$here/runtime-events.sh"
original_mask="$(umask)"
umask 077

usage() {
  echo 'host.sh start DIR ISSUE | resume DIR ISSUE CONTEXT | snapshot DIR [--timing] [--results]' >&2
  echo 'host.sh seal DIR CONTEXT' >&2
  echo 'host.sh call DIR CONTEXT [--capture] [--timing] standard|direct|inherited --role ROLE COMMAND ...' >&2
  exit 2
}
reject() {
  echo 'Invalid or unavailable host task, repository, issue or run binding.' >&2
  exit 2
}

# Only lock for binding changes and slot reservation, never across business I/O.
# A stale lock needs inspection. Do not reclaim a possibly live reservation.
lock() {
  local i
  [[ -d "$dir" && ! -L "$dir" && -O "$dir" ]] || reject
  for ((i=0; i<100; i++)); do
    if mkdir "$dir/.lock" 2>/dev/null; then
      trap 'rmdir "$dir/.lock" 2>/dev/null || :' EXIT
      return
    fi
    sleep 0.05
  done
  reject
}
unlock() {
  trap - EXIT
  rmdir "$dir/.lock"
}
replace() {
  printf '%s\n' "$2" > "$dir/.lock/next"
  mv -f "$dir/.lock/next" "$dir/$1"
}
read_line() {
  local extra
  [[ -f "$1" && ! -L "$1" ]] || reject
  {
    IFS= read -r line || reject
    if IFS= read -r extra || [[ -n "$extra" ]]; then reject; fi
  } < "$1"
}
load_task() {
  local header='^host v1 (s-[0-9a-f]{32}) (t-[0-9a-f]{32}) ([1-9][0-9]*) (0|[1-9][0-9]*)$'
  read_line "$dir/host"
  [[ "$line" =~ $header ]] || reject
  scope="${BASH_REMATCH[1]}"; task="${BASH_REMATCH[2]}"
  issue="${BASH_REMATCH[3]}"; count="${BASH_REMATCH[4]}"
  [[ ${#count} -le 15 ]] || reject
}
check_context() {
  _iloop_context "$1"
  [[ "$1" == v3:* && "$_ILOOP_CTX_ISSUE" == "$issue" && "$_ILOOP_CTX_RUN" != unknown ]] || reject
}
bind_task() {
  local pattern='^v2 (0|[1-9][0-9]{0,14}) (open|complete) '
  lock
  load_task
  read_line "$dir/context"
  # Legacy bindings remain usable but cannot acquire a retrospective count.
  witness=
  if [[ "$line" =~ $pattern ]]; then
    witness="${BASH_REMATCH[1]}"; state="${BASH_REMATCH[2]}"
    if [[ "$state" == complete ]]; then
      [[ "$mode" == seal ]] || reject
    else
      [[ "$witness" == "$count" ]] || reject
    fi
  fi
  [[ "$line" == "${witness:+v2 $witness $state }$scope $task $1" ]] || reject
  check_context "$1"
}
save_context() {
  replace context "${witness:+v2 $witness $state }$scope $task $1"
}

# Mirror git-ops argument positions, not its event emission. In particular
# pr-view takes a PR number, while guard can omit the ticket altogether.
classify() {
  local target="$issue"
  action=unknown
  case "$1" in
    guard) action=guard; target="${3-$issue}" ;;
    doctor|platform) action="$1" ;;
    issue)
      case "${2:-}" in
        list|create) action="issue.$2" ;;
        get)
          action=issue.get; target="${3:-}"
          if [[ $# == 4 && "$4" == --strict && "$version" == v2 ]]; then action=issue.get.strict; fi ;;
        evidence|timeline|summary|comment|label|priority|status|close|reopen)
          action="issue.$2"; target="${3:-}" ;;
        retry|claim)
          target="${3:-}"
          case "$2.${4:-}" in
            retry.get|retry.incr|retry.reset|claim.get|claim.claim|claim.release)
              action="issue.$2.$4" ;;
          esac ;;
      esac ;;
    integration)
      case "${2:-}" in
        push|pr-list|pr-create|local) action="integration.$2"; target="${3:-}" ;;
        pr-view|release-view|release-create) action="integration.$2" ;;
      esac ;;
    workspace|smoke|labels)
      case "$1.${2:-}" in
        workspace.start|workspace.finish) action="$1.$2"; target="${3:-}" ;;
        smoke.read) action=smoke.read; target="${3-$issue}" ;;
        workspace.status|smoke.sandbox|smoke.require-origin|labels.init) action="$1.$2" ;;
      esac ;;
  esac
  [[ "$target" == "$issue" ]] || reject
}

filter_records() {
  LC_ALL=C awk -v capture_slot="${1:-}" -v capture_scope="${scope:-}" -v capture_task="${task:-}" \
    -f "$here/event-schema.awk" -f "$here/host-results.awk" -f "$here/host-records.awk"
}
snapshot() {
  local slot path file
  [[ -d "$dir" && ! -L "$dir" && -O "$dir" ]] || reject
  load_task
  printf '%s\n' "$line"
  # Enumerate extant slots, including any outside an inconsistent high-water
  # mark. The reducer checks gaps against the independently stored count.
  for path in "$dir"/[1-9]*; do
    [[ -e "$path" || -L "$path" ]] || continue
    slot="${path##*/}"
    [[ "$slot" =~ ^[1-9][0-9]*$ && -d "$path" && ! -L "$path" ]] || reject
    for file in dispatch started finish receipt duplicate; do
      [[ -e "$path/$file" || -L "$path/$file" ]] || continue
      [[ -f "$path/$file" && ! -L "$path/$file" ]] || reject
      [[ "$file" == receipt && ! -s "$path/$file" ]] && continue
      read_line "$path/$file"
      [[ "$line" == "$file $slot "* ]] || reject
      printf '%s\n' "$line"
    done
  done
}

# Both probes use the same interpreter and OS monotonic clock. Avoid
# Windows Store aliases. Never send the command, stdin or private channels.
clock_init() {
  local name
  for name in python3 python; do
    clock_bin="$(type -P "$name")" || continue
    case "$clock_bin" in *[Ww]indows[Aa]pps/*) continue ;; esac
    return 0
  done
  clock_bin=""
}
clock_read() {
  [[ -n "$clock_bin" ]] || return 1
  unset ILOOP_CLAIM_REF ILOOP_CLAIM_FD ILOOP_CONTEXT
  "$clock_bin" -I -S -c '
import sys, time
info = time.get_clock_info("monotonic")
if sys.version_info < (3, 10) or not info.monotonic or info.adjustable or info.resolution > .001:
    sys.exit(1)
print(sys.platform, time.monotonic_ns() // 1000)
' </dev/null 3>&- 4>&- 5>&-
}
record_time() {
  local last="" value=no-clock pattern='^([a-z0-9]+) ([0-9]{1,18})$' domain a b eid
  local tag index v ticket act who run_id prev_id stamp
  if [[ -n "$first_tick" ]]; then
    last="$(clock_read)" || last=""
    if [[ -n "$last" ]]; then
      value=invalid
      if [[ "$first_tick" =~ $pattern ]]; then
        domain="${BASH_REMATCH[1]}"; a="${BASH_REMATCH[2]}"
        if [[ "$last" =~ $pattern ]]; then
          b="${BASH_REMATCH[2]}"
          if [[ "$domain" != "${BASH_REMATCH[1]}" ]]; then value=reset
          elif ((10#$b < 10#$a)); then value=negative
          else value=$(( (10#$b - 10#$a) / 1000 )); fi
        fi
      fi
    fi
  fi
  # Bind at collection, not later to whatever receipt happens to be present.
  [[ -f "$slot/receipt" && ! -L "$slot/receipt" ]] || return 1
  read -r tag index v ticket act who run_id prev_id eid stamp < "$slot/receipt" || return 1
  (set -C; printf 'timing %s v1 %s %s mono-ms %s\n' "$n" "$issue" "$eid" "$value" > "$slot/timing")
}

export_times() {
  local path key result
  printf 'timings v1\n'
  for path in "$dir"/[1-9]*/timing; do
    [[ -f "$path" && ! -L "$path" ]] || continue
    key="${path%/*}"; key="${key##*/}"
    [[ "$key" =~ ^[1-9][0-9]*$ ]] || continue
    if result="$(LC_ALL=C awk -v export_slot="$key" -f "$here/event-schema.awk" \
        -f "$here/metrics-timing.awk" < "$path" 2>/dev/null)"; then
      printf '%s\n' "$result"
    else
      printf 'timing %s invalid\n' "$key"
    fi
  done
}

result_filter() {
  LC_ALL=C awk -v result_export="$1" -v result_slot="$2" \
    -f "$here/event-schema.awk" -f "$here/host-results.awk"
}

export_results() {
  local path key kind row
  printf 'results v1\n'
  for path in "$dir"/[1-9]*/{process,outcome}; do
    [[ -e "$path" || -L "$path" ]] || continue
    kind="${path##*/}"
    key="${path%/*}"; key="${key##*/}"
    [[ "$key" =~ ^[1-9][0-9]*$ ]] || continue
    if [[ -f "$path" && ! -L "$path" ]] &&
       row="$(result_filter "$kind" "$key" 2>/dev/null < "$path")"; then
      printf '%s\n' "$row"
    else
      printf '%s %s invalid\n' "$kind" "$key"
    fi
  done
}

results=off
timing=off
[[ $# -ge 2 && -n "$2" ]] || usage
mode="$1"; dir="$2"; shift 2
case "$dir" in /*) ;; *) dir="$PWD/$dir" ;; esac
case "$mode" in
  snapshot)
    while (( $# )); do
      case "$1" in
        --timing) [[ "$timing" == off ]] || usage; timing=on ;;
        --results) [[ "$results" == off ]] || usage; results=on ;;
        *) usage ;;
      esac
      shift
    done
    # Treat even our own files as untrusted. Never stream a partial export.
    result="$(snapshot | filter_records)" || exit 2
    printf '%s\n' "$result"
    if [[ "$timing" == on ]]; then export_times; fi
    if [[ "$results" == on ]]; then export_results; fi
    exit ;;
  seal)
    [[ $# == 1 ]] || usage
    bind_task "$1"
    [[ -n "$witness" ]] || reject
    if [[ "$state" == open ]]; then
      # Reservation releases the lock before launch. Only finish proves
      # the host has stopped writing a slot, including interrupted calls.
      pattern='^finish ([1-9][0-9]*) (completed|interrupted) (reliable|failed|off)$'
      for ((i=1; i<=witness; i++)); do
        [[ -d "$dir/$i" && ! -L "$dir/$i" ]] || reject
        read_line "$dir/$i/finish"
        [[ "$line" =~ $pattern && "${BASH_REMATCH[1]}" == "$i" ]] || reject
      done
      state=complete
      save_context "$1"
    fi
    unlock
    printf 'seal v1 %s %s %s %s complete\n' "$scope" "$task" "$issue" "$witness"
    exit ;;
  start|resume)
    [[ "${1:-}" =~ ^[1-9][0-9]*$ ]] || usage
    if [[ "$mode" == start ]]; then
      [[ $# == 1 ]] || usage
      issue="$1"
      scope="s-$(_iloop_evt_rand_hex)" || reject
      task="t-$(_iloop_evt_rand_hex)" || reject
      prev=unknown
      mkdir "$dir" 2>/dev/null || reject
      lock
      witness=0; state=open
      replace host "host v1 $scope $task $issue 0"
    else
      [[ $# == 2 ]] || usage
      bind_task "$2"
      [[ "$1" == "$issue" ]] || reject
      prev="$_ILOOP_CTX_RUN"
    fi
    ctx="$(bash "$here/run.sh" "$mode" "$@")" || reject
    check_context "$ctx"
    [[ "$_ILOOP_CTX_PREV" == "$prev" && "$_ILOOP_CTX_RUN" != "$prev" ]] || reject
    save_context "$ctx"
    unlock
    printf '%s\n' "$ctx"
    exit ;;
  call)
    [[ $# -ge 5 ]] || usage
    ctx="$1"; shift
    capture=off
    if [[ "$1" == --capture ]]; then capture=on; shift; fi
    if [[ "${1:-}" == --timing ]]; then timing="$capture"; shift; fi
    [[ $# -ge 4 && "$2" == --role ]] || usage
    entry="$1"; role="$3"; shift
    case "$role" in planner|developer|reviewer) ;; *) usage ;; esac
    version=v2
    case "$entry" in
      standard) command=(bash "$here/run.sh" --context "$ctx") ;;
      inherited) command=(bash "$here/git-ops.sh"); export ILOOP_CONTEXT="$ctx" ;;
      direct) command=(bash "$here/git-ops.sh"); version=v1 ;;
      *) usage ;;
    esac ;;
  *) usage ;;
esac

bind_task "$ctx"
classify "${@:3}"
timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || reject
n=$((count+1))
[[ ${#n} -le 15 ]] || reject
slot="$dir/$n"
# Reserve independently of the snapshot header, before any business I/O.
if [[ -n "$witness" ]]; then
  witness=$((witness+1))
  save_context "$ctx"
fi
replace host "host v1 $scope $task $issue $n"
mkdir "$slot"
printf 'dispatch %s %s %s %s %s %s %s %s %s %s\n' \
  "$n" "$timestamp" "$entry" "$version" "$issue" "$action" "$role" \
  "$capture" "$_ILOOP_CTX_RUN" "$_ILOOP_CTX_PREV" > "$slot/dispatch"
unlock

# The signal and capture paths never re-enter the business command.
finish() {
  (set -C; printf 'finish %s %s %s\n' "$n" "$1" "$2" > "$slot/finish") 2>/dev/null || :
}
interrupted() {
  trap - HUP INT TERM
  finish interrupted "$channel"
  exit "$1"
}
save_result() {
  (set -C; [[ ! -e "$slot/$1" && ! -L "$slot/$1" ]] &&
    printf '%s\n' "$2" > "$slot/$1") 2>/dev/null
}
receive() {
  # An early parser failure must not close the pipe under the writer.
  local rows row
  # Only validated projections can reach shell memory. Keep the
  # original receipt independent of errors writing the optional observation.
  if rows="$(filter_records "$n")" &&
     (set -C; printf '%s' "${rows%%$'\n'*}${rows:+$'\n'}" > "$slot/.receipt") &&
     mv "$slot/.receipt" "$slot/receipt"; then
    while IFS= read -r row; do
      case "$row" in
        "outcome "*) save_result outcome "$row" || : ;;
        "duplicate "*) save_result duplicate "$row" || return 1 ;;
      esac
    done <<< "$rows"
    return 0
  fi
  cat >/dev/null
  return 1
}
launch() {
  # Startup evidence belongs to the business child, not the dispatch intent.
  printf 'started %s %s %s %s\n' "$n" "$scope" "$task" "$issue" > "$slot/started" || exit 2
  umask "$original_mask"
  if [[ "$capture" == on ]]; then export ILOOP_EVENTS_FD=3; fi
  exec "${command[@]}" "$@"
}
channel=off
if [[ "$capture" == on ]]; then channel=failed; fi
trap 'interrupted 129' HUP
trap 'interrupted 130' INT
trap 'interrupted 143' TERM
[[ -f "${command[1]}" && -r "${command[1]}" ]] || reject

set +e
if [[ "$timing" == on ]]; then
  clock_init
  first_tick="$(clock_read 2>/dev/null)" || first_tick=""
fi
if [[ "$capture" == on ]]; then
  # fd 5 temporarily preserves stdout around the private pipe. stdin, stderr
  # and the caller's private fd 4 are untouched in the business child.
  {
    launch "$@" 3>&1 1>&5 5>&- |
      receive 2>/dev/null 4>&- 5>&-
    statuses=("${PIPESTATUS[@]}")
  } 5>&1
  rc="${statuses[0]}"
  if [[ "${statuses[1]}" == 0 ]]; then channel=reliable; fi
else
  (launch "$@") 3>&-
  rc=$?
fi
if [[ "$timing" == on ]]; then record_time 2>/dev/null || :; fi
if [[ "$capture" == on && "$version" == v2 && "$action" != unknown ]]; then
  # Check the shared action table even when no terminal was captured.
  row="process $n v1 $scope $task $issue $action $role $_ILOOP_CTX_RUN $_ILOOP_CTX_PREV $rc"
  if result_filter process "$n" 3>&- 4>&- >/dev/null 2>&1 <<< "$row"; then
    save_result process "$row" || :
  fi
fi
if ((rc > 128)); then
  finish interrupted "$channel"
else
  finish completed "$channel"
fi
exit "$rc"
