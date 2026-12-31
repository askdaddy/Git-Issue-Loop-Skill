#!/usr/bin/env bash
# Explicit read-only selection, or a pure offline reduction of stdin.
set -euo pipefail
export LC_ALL=C
here="$(cd "$(dirname "$0")" && pwd)"
usage() {
  echo 'usage: metrics.sh select HOST/OWNER/REPO ISSUE... | report HOST/OWNER/REPO FROM TO ASOF < snapshot' >&2
  echo '       metrics.sh host-report FROM TO ASOF [--seal FILE] < host-snapshot' >&2
  echo '       metrics.sh timeline HOST/OWNER/REPO ISSUE...' >&2
  exit 2
}
repo="${2:-}"
[[ "${1:-}" == host-report || "$repo" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*/[a-zA-Z0-9_.-]+(/[a-zA-Z0-9_.-]+)+$ ]] || usage
case "${1:-}" in
  select|timeline)
    [[ $# -ge 3 ]] || usage
    mode="$1"
    shift 2
    # One unambiguous fetch remote. Never display URLs, raw notes or CLI errors.
    fail() { echo 'Cannot establish matching repository and issue evidence.' >&2; exit 1; }
    unset GH_REPO GITLAB_REPO ILOOP_EVENTS_FD
    [[ "$(git remote 2>/dev/null)" == origin ]] || fail
    url="$(git remote get-url --all origin 2>/dev/null)" || fail
    [[ "$url" != *$'\n'* ]] || fail
    case "$url" in
      git@*:*) remote="${url#git@}"; remote="${remote%%:*}/${remote#*:}" ;;
      https://*) remote="${url#https://}" ;;
      ssh://git@*) remote="${url#ssh://git@}" ;;
      *) fail ;;
    esac
    remote="${remote%/}"
    [[ "${remote%.git}" == "$repo" ]] || fail
    case "/$repo/" in */./*|*/../*) fail ;; esac
    for num in "$@"; do [[ "$num" =~ ^[1-9][0-9]*$ ]] || usage; done
    printf 'snapshot v1 %s sample history\n' "$repo"
    seen=" "
    for num in "$@"; do
      args=(evidence "$num")
      if [[ "$mode" == timeline ]]; then
        [[ "$seen" != *" $num "* ]] || continue
        seen+="$num "
        args=(timeline "$num" "$repo")
      fi
      if ! rows="$(bash "$here/git-ops.sh" --role planner issue "${args[@]}" </dev/null 2>/dev/null)"; then
        printf 'ticket %s missing\n' "$num"
      else
        if [[ "$mode" == timeline ]]; then printf 'ticket %s partial\n' "$num"; fi
        printf '%s\n' "$rows"
      fi
    done
    ;;
  report|host-report)
    seal=""
    reader=(-f "$here/event-schema.awk" -f "$here/metrics-timing.awk")
    if [[ "$1" == host-report ]]; then
      if [[ $# == 6 && "$5" == --seal && -n "$6" ]]; then
        seal="$6"
        [[ -f "$seal" && ! -L "$seal" && -r "$seal" ]] || seal=""
      else
        [[ $# == 4 ]] || usage
      fi
      repo=""
      shift
      reader+=(-f "$here/host-results.awk" -f "$here/metrics-host.awk")
    else
      [[ $# == 5 ]] || usage
      shift 2
    fi
    # Pass arguments as data, never awk source, file names or escape-bearing -v values.
    result="$(REPO="$repo" START="$1" STOP="$2" ASOF="$3" HOST_SEAL="$seal" \
      awk "${reader[@]}" -f "$here/metrics.awk" -f "$here/metrics-timeline.awk" \
        -f "$here/metrics-delivery.awk" -f "$here/metrics-facts.awk" -f "$here/metrics-events.awk")" || exit 2
    printf '%s\n' "$result" | sort
    ;;
  *) usage ;;
esac
