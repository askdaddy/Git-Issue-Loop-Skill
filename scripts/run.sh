#!/usr/bin/env bash
# Host entry point. Pass the context in memory, never via a shared "latest run".
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/runtime-events.sh"

usage() {
  echo 'run.sh start ISSUE [-- PROGRAM ...] | resume ISSUE PREVIOUS_CONTEXT [-- PROGRAM ...]' >&2
  echo 'run.sh [--context CONTEXT] --role ROLE ... | render NODE BODY | events' >&2
  exit 2
}

case "${1:-}" in
  events)
    [[ $# == 1 ]] || usage
    # Input is the emitter's flat NDJSON, not arbitrary or reserialized JSON.
    # Preserve unkeyed records separately. A conflict invalidates the stream.
    LC_ALL=C awk '
      function bad() {print "invalid runtime event at line " NR > "/dev/stderr"; exit 2}
      {
        if ($0 !~ /^\{"schema":"iloop\.runtime\.v[12]",.*\}$/) bad()
        n=split(substr($0,2,length($0)-2), fields, ",")
        id=""
        for (i=1;i<=n;i++) {
          if (fields[i] !~ /^"[a-z_]+":("[a-zA-Z0-9_.:-]+"|[0-9]+)$/) bad()
          if (fields[i] !~ /^"event_id":/) continue
          if (id!="") bad()
          id=substr(fields[i],13,length(fields[i])-13)
          if (id!="unknown" && (length(id)!=34 || id !~ /^e-[0-9a-f]+$/)) bad()
        }
        if (id=="" || id=="unknown") {print; next}
        if (!(id in seen)) {seen[id]=$0; print; next}
        if (seen[id]!=$0) {print "event_id conflict at line " NR > "/dev/stderr"; exit 1}
      }'
    exit
    ;;
  start|resume)
    mode="$1"; shift
    [[ "${1:-}" =~ ^[1-9][0-9]*$ || "${1:-}" == unknown ]] || usage
    issue="$1"; shift
    previous=unknown
    if [[ "$mode" == resume ]]; then
      [[ $# -ge 1 ]] || usage
      _iloop_context "$1"
      shift
      if [[ "$issue" != unknown && "$issue" == "$_ILOOP_CTX_ISSUE" ]]; then
        previous="$_ILOOP_CTX_RUN"
      fi
    fi
    # No parent shell state is assumed. An explicit, invalid override is never
    # repaired into an unrelated identity. A resume always starts a new run.
    run=unknown
    if [[ "$mode" == start && -n "${ILOOP_RUN_ID:-}" ]]; then
      if [[ "$ILOOP_RUN_ID" =~ ^r-[0-9a-f]{32}$ ]]; then run="$ILOOP_RUN_ID"; fi
    elif hex="$(_iloop_evt_rand_hex)"; then
      run="r-$hex"
    fi
    # Preserve the explicit legacy override and non-Git callers. Generated
    # Git contexts additionally bind to the local repository, including on
    # resume. An invalid predecessor never supplies a previous run ID.
    if [[ "$run" != unknown && ( "$mode" != start || -z "${ILOOP_RUN_ID:-}" ) ]] &&
       repo="$(_iloop_repo_key)"; then
      export ILOOP_CONTEXT="v3:$issue:$run:$previous:$repo"
    else
      export ILOOP_CONTEXT="v2:$issue:$run:$previous"
    fi
    if [[ $# == 0 ]]; then printf '%s\n' "$ILOOP_CONTEXT"; exit 0; fi
    [[ $# -ge 2 && "$1" == -- ]] || usage
    shift
    exec "$@"
    ;;
  --context)
    [[ $# -ge 3 ]] || usage
    export ILOOP_CONTEXT="$2"
    shift 2
    ;;
esac

# A lost host binding is observable as unknown. Do not silently mint four
# unrelated identities in the children. Direct git-ops.sh remains v1.
export ILOOP_CONTEXT="${ILOOP_CONTEXT:-unknown}"
if [[ "${1:-}" == render ]]; then
  [[ $# == 3 ]] || usage
  _iloop_context "$ILOOP_CONTEXT"
  source "$here/summary.sh"
  summary_render "$2" "$3"
  exit
fi
exec bash "$here/git-ops.sh" "$@"
