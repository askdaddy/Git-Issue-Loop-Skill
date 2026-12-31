# Sourced by git-ops.sh after matching the unique origin. Only generated
# endpoints and GETs, never a URL supplied by a response or a comment.
timeline_api() {
  local endpoint="$1" filter="$2" rows
  shift 2
  case "$platform" in
    gh|glab) "$platform" api --hostname "$host" -X GET "$@" "$endpoint" --jq "$filter" ;;
    tea)
      # tea 0.16 writes --include headers to stderr. Buffer the projection
      # separately so no header can become part of a JSON document.
      if [[ $# -gt 0 ]]; then
        filter="if .==null then \"Null\" else ($filter) end"
      fi
      {
        rows="$(tea api --remote origin -X GET "$@" "$endpoint" 2>&5 | jq -r "$filter")" || return 1
        printf '%s\n' "$rows"
      } 5>&1 ;;
  esac
} 2>/dev/null

# Validate one projected page, including any pagination metadata the CLI
# exposes. Never return raw headers, error messages, or unexpected CLI text.
timeline_page() {
  LC_ALL=C awk -v num="$num" -v stream="$stream" -v page="$page" -v seen="$seen" -v total="$total" '
    function fail() { bad=1; exit 1 }
    function sha(x) { return (length(x)==40 || length(x)==64) && x~/^[0-9a-f]+$/ }
    function more(value) {
      if (hint && hint!=value) gap=1
      hint=value
    }
    { sub(/\r$/, "") }
    !body && /^N[0-9]+$/ { count=substr($0,2)+0; body=1; next }
    # A nil slice in Gitea can represent an empty timeline. Require a
    # matching server count rather than treating any null as empty.
    !body && $0=="Null" && stream=="tea" && total==0 { count=0; body=1; next }
    !body {
      name=tolower($1)
      if (/^HTTP\//) { if ($2!=200) fail(); http=1 }
      else if (name=="x-total:" || name=="x-total-count:") {
        if ($2!~/^[0-9]+$/ || (total>=0 && total!=$2)) fail()
        total=$2
      } else if (name=="x-page:" && $2!=page) fail()
      else if (name=="x-total-pages:") {
        if ($2!~/^[0-9]+$/ || ($2<page && !(page==1 && $2==0))) fail()
        more($2>page ? 1 : -1)
      } else if (name=="x-next-page:") {
        if ($2!="" && $2!=page+1) gap=1
        more($2=="" ? -1 : 1)
      } else if (name=="link:") {
        n=split(tolower($0),links,",")
        for (i=1;i<=n;i++) if (links[i]~/rel="next"/) {
          if (links[i]!~("[?&]page=" (page+1) "([&>]|$)")) gap=1
          more(1)
        }
      } else if (NF && $1!~/^[a-zA-Z0-9-]+:$/) fail()
      next
    }
    $0=="!field" { field=1; next }
    /^K[1-9][0-9]*$/ { row[++nr]=$0; next }
    $2!=num || $3!=stream || $4!~/^[1-9][0-9]*$/ { fail() }
    $1=="candidate" && NF==4 { row[++nr]=$0; next }
    $1=="defect" && NF==6 && $5~/^(qa|delivery|both)$/ &&
        $6~/^(malformed|edited|duplicate|wrong-issue|wrong-repo|wrong-branch|unsupported-version)$/ { row[++nr]=$0; next }
    $5=="v1" && $6~/^[1-9][0-9]*$/ && length($6)<=15 {
      if (($1=="qa" && NF==8 && $7~/^(pass|fail|unknown)$/ && sha($8)) ||
          ($1=="delivery" && NF==11 && $7~/^[1-9][0-9]*$/ && $8~/^[1-9][0-9]*$/ &&
           sha($9) && $10~/^[a-zA-Z0-9_.\/-]+$/ && $11~/^[0-9-]+T[0-9:]+Z$/)) { row[++nr]=$0; next }
    }
    $1=="point" && NF==7 && length($5)==20 && $5~/^[0-9-]+T[0-9:]+Z$/ {
      if (($6~/^(add|drop)$/ && $7~/^(research|innovation|plan|execute|review|blocked|verified)$/) ||
          ($6~/^(close|reopen|system)$/ && $7=="-") ||
          (stream=="gl-state" && $6=="opened" && $7=="-") ||
          ($6~/^(note|edited)$/ && ($7=="-" || $7~/^[1-9][0-9]*$/)) ||
          ($6=="pr" && $7~/^[1-9][0-9]*$/)) { row[++nr]=$0; next }
    }
    { fail() }
    END {
      if (bad || !body || count>100 || (!count && nr)) exit 1
      if (total>=0) {
        if (seen+count>total) exit 1
        more(seen+count<total ? 1 : -1)
      }
      if (!count && hint==1) exit 1
      # A server can cap the requested size. Without a reliable end signal,
      # read through an empty page instead of assuming a short page is last.
      if (!hint && (!count || (http && stream=="gh" && count<100))) hint=-1
      print count,total,hint+0,(gap ? "page" : field ? "field" : "ok")
      for (i=1;i<=nr;i++) print row[i]
    }'
}

timeline_pages() {
  local stream="$1" path="$2" filter page=1 seen=0 total=-1 hint=0 count
  local previous="" lines result next_hint fields status=complete reason=ok observed
  filter="\"$stream\" as \$stream | null as \$detail_id | $prefix $projection"
  while :; do
    if ! result="$(timeline_api "$base/$path?$size&page=$page" "$filter" --include |
                    timeline_page)"; then
      if [[ $page == 1 ]]; then reason=unavailable; else reason=page; fi
      break
    fi
    read -r count total next_hint fields <<< "$result"
    lines=""
    if [[ "$result" == *$'\n'* ]]; then lines="${result#*$'\n'}"; fi
    if [[ $hint == 1 && $count == 0 ]] ||
       [[ $count != 0 && ( -n "$lines" || $hint == 0 ) && "$count:$lines" == "$previous" ]]; then
      reason=page
      break
    fi
    [[ -z "$lines" ]] || printf '%s\n' "$lines"
    previous="$count:$lines"
    hint="$next_hint"
    seen=$((seen + count))
    page=$((page + 1))
    if [[ $fields == page ]]; then reason=page; break; fi
    if [[ $fields == field ]]; then reason=field; fi
    [[ $hint != -1 ]] || break
    # Bound a broken API that keeps returning nonempty pages indefinitely.
    if [[ $page -gt 1000 ]]; then reason=page; break; fi
  done
  if [[ $reason != ok ]]; then status=partial; fi
  if [[ $page == 1 ]]; then status=missing; fi
  observed="$(date -u +%Y-%m-%dT%H:%M:%SZ)" || return 1
  printf 'stream %s %s %d %s %s %s\n' "$num" "$stream" "$((page - 1))" "$observed" "$status" "$reason"
}

# The raw total can match even when pages overlap or repeat in another
# order. Check stable event IDs across this issue and source only. A
# candidate number identifies a PR, not the event that mentioned it.
timeline_stream() {
  timeline_pages "$@" | LC_ALL=C awk '
    $1=="stream" { status=$0; next }
    /^K/ { if (seen[$0]++) gap=1; next }
    $1~/^(point|qa|delivery|defect)$/ {
      id=($1=="point" ? "point" : "declaration") SUBSEP $4
      if (id in ids) {
        gap=1
        # Conflicting versions cannot establish either fact.
        if (rows[ids[id]]!=$0) rows[ids[id]]=""
        next
      }
      ids[id]=n+1
    }
    { rows[++n]=$0 }
    END {
      if (!status) exit 1
      for (i=1;i<=n;i++) {
        if (!rows[i]) continue
        $0=rows[i]
        if ($6=="close" && (!first || $5<first)) first=$5
        if ($6=="opened") opened[++m]=$0
        else print
      }
      # GitLab also uses opened at creation. Only an opening after
      # a reliable closure can be a reopen, regardless of page order.
      for (i=1;i<=m;i++) {
        $0=opened[i]
        if (first && $5>first) { $6="reopen"; print }
        else if ($5==first) tie=1
      }
      $0=status
      if (gap) { $6="partial"; $7="page" }
      else if (tie && $6=="complete") { $6="partial"; $7="field" }
      print
    }'
}

# Validate the CLI projection before using the UTC timestamp for ordering.
timeline_created() {
  local year month day limit=31
  [[ "$1" =~ ^([0-9]{4})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]Z$ ]] || return 1
  year=$((10#${BASH_REMATCH[1]})); month="${BASH_REMATCH[2]}"; day=$((10#${BASH_REMATCH[3]}))
  case "$month" in
    04|06|09|11) limit=30 ;;
    02) limit=$((28 + (year%4==0 && (year%100!=0 || year%400==0)))) ;;
  esac
  ((year>=1971 && day<=limit))
}

# The only endpoint suffix obtained from a declaration is a validated
# positive number. Reuse one detail response per PR in this issue.
timeline_checks() {
  local row pr sha branch when value state target oid created filter path
  local cache=$'\n' LC_ALL=C
  path="${base%/issues/*}/pulls"
  if [[ "$platform" == glab ]]; then path="${base%/issues/*}/merge_requests"; fi
  while IFS= read -r row; do
    if [[ "$row" != "delivery "* ]]; then printf '%s\n' "$row"; continue; fi
    read -r _ _ _ _ _ _ _ pr sha branch when <<< "$row"
    [[ "$pr" =~ ^[1-9][0-9]*$ ]] || return 1
    if [[ "$cache" == *$'\n'"$pr "* ]]; then
      value="${cache#*$'\n'"$pr "}"
      value="${value%%$'\n'*}"
    else
      filter="null as \$stream | $pr as \$detail_id | $prefix $projection"
      value="$(timeline_api "$path/$pr" "$filter")" || value=missing-pr
      if [[ "$value" == *$'\n'* ]]; then value=missing-field; fi
      cache+="$pr $value"$'\n'
    fi
    read -r state target oid created <<< "$value"
    case "$state" in
      detail)
        if ! timeline_created "$created"; then state=missing-field
        elif [[ "$target" != "$branch" ]]; then state=wrong-branch
        elif [[ "$oid" != "$sha" ]]; then state=wrong-sha
        elif [[ "$created" > "$when" ]]; then state=late-pr
        else state=verified; fi ;;
      wrong-pr|wrong-repo|wrong-branch|wrong-sha|missing-pr) ;;
      *) state=missing-field ;;
    esac
    printf '%s %s\n' "${row% * *}" "$state"
  done
}

timeline_read() {
  local num="$1" repo="$2" platform host="${2%%/*}" slug="${2#*/}"
  local base prefix projection target meta id project size=per_page=100 rows
  platform="$(detect_platform)" || return 1
  case "$platform" in
    gh|tea)
      [[ "$slug" != */*/* ]] || return 1
      if [[ "$platform" == tea ]]; then
        command -v jq >/dev/null 2>&1 || return 1
        size=limit=50
      fi
      base="repos/$slug/issues/$num"
      target='.number==$num and .html_url==("https://"+$repo+"/issues/"+($num|tostring)) and .pull_request==null' ;;
    glab)
      base="projects/${slug//\//%2F}/issues/$num"
      target='.iid==$num and .merge_request==null and .pull_request==null and (.project_id|type)=="number" and
        (.web_url==("https://"+$repo+"/-/issues/"+($num|tostring)) or
         .web_url==("https://"+$repo+"/-/work_items/"+($num|tostring)))' ;;
    *) return 1 ;;
  esac
  prefix="\"$platform\" as \$platform | \"$host\" as \$host | \"$repo\" as \$repo | $num as \$num |"
  meta="$(timeline_api "$base" "$prefix if ($target) and (.id|type)==\"number\" then
     \"M \\(.id) \\(.project_id)\" else error(\"target\") end")" || return 1
  [[ "$meta" =~ ^M\ ([1-9][0-9]*)\ (null|[1-9][0-9]*)$ ]] || return 1
  id="${BASH_REMATCH[1]}"; project="${BASH_REMATCH[2]}"
  prefix="$prefix $id as \$id | $project as \$project |"
  projection="$(cat "$(dirname "${BASH_SOURCE[0]}")/timeline.jq")" || return 1
  rows="$(
    if [[ "$platform" == glab ]]; then
      timeline_stream gl-state resource_state_events &&
      timeline_stream gl-label resource_label_events &&
      timeline_stream gl-note notes &&
      timeline_stream gl-mr related_merge_requests
    else
      timeline_stream "$platform" timeline
    fi
  )" || return 1
  if [[ "$rows" == *"delivery "* ]]; then timeline_checks <<< "$rows"
  else printf '%s\n' "$rows"; fi
}
