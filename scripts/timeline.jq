# One scoped API page. Never pass through event text, labels, URLs or actors.
($repo | ltrimstr($host + "/")) as $path |
("https://" + $repo) as $web |
(if $platform == "tea" then "https://" + $host + "/api/v1"
 elif $host == "github.com" then "https://api.github.com"
 else "https://" + $host + "/api/v3" end + "/repos/" + $path) as $api |
($web + (if $platform == "gh" then "/pull/" elif $platform == "tea" then "/pulls/"
         else "/-/merge_requests/" end)) as $pull |

def positive:
  type == "number" and . <= 9007199254740991 and (tostring | test("\\A[1-9][0-9]*\\z"));

# Normalize RFC3339 offsets. Retain whole seconds only, never order subsecond ties.
def utc:
  if type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?(Z|[+-][0-9]{2}:[0-5][0-9])\\z")
  then try (
    (.[0:19] + "Z") as $base |
    ($base | fromdateiso8601) as $t |
    (if endswith("Z") then 0 else
      ((.[-5:-3] | tonumber) * 60 + (.[-2:] | tonumber)) *
      (if .[-6:-5] == "-" then -1 else 1 end) end) as $offset |
    if endswith("-00:00") or $offset < -840 or $offset > 840 or ($t | todateiso8601) != $base
    then null else ($t - $offset * 60 | todateiso8601) end
  ) catch null else null end;

def point($kind; $value):
  (.created_at | utc) as $time |
  if (.id | positive) and $time != null and ($time | test("\\A[0-9]{4}-") and . >= "1971")
  then "point \($num) \($stream) \(.id) \($time) \($kind) \($value)"
  else "!field" end;

def candidate($pr): "candidate \($num) \($stream) \($pr)";

def phase($action):
  .label.name as $name |
  if ($name | type) != "string" or $name == "" or $action == null then "!field"
  elif ($name | test("\\Ariper-(research|innovation|plan|execute|review|verified|blocked)\\z"))
  then point($action; $name[6:]) else empty end;

def oid: type == "string" and test("\\A([0-9a-f]{40}|[0-9a-f]{64})\\z");
def branch:
  type == "string" and test("\\A[A-Za-z0-9_][A-Za-z0-9_./-]*\\z") and
  (test("\\.\\.|//|/\\.|\\.lock(/|\\z)|[./]\\z") | not);
def serial: type == "string" and test("\\A[1-9][0-9]{0,15}\\z") and (tonumber | positive);

# No search for a heading or link. Only the first line after an optional
# summary envelope can declare evidence. Never pass through an invalid token.
def declaration($kind):
  select((.id | positive) and (.body | type) == "string" and (.created_at | utc) != null) |
  (.body | split("\n") | map(rtrimstr("\r"))) as $lines |
  (if ($lines[0] // "") | test("\\A<!-- iloop-summary run_id=(r-[0-9a-f]{32}|unknown) node=[1-9][0-9]* -->\\z")
   then $lines[1] else $lines[0] end) as $line |
  select($line != null and ($line | test("\\A<!-- iloop-(qa|delivery)\\b"))) |
  [.body | match("<!-- iloop-(qa|delivery)\\b"; "g") | .captures[0].string] as $marks |
  (if ($marks | unique | length) > 1 then "both" else $marks[0] end) as $what |
  ($line | split(" ")) as $f |
  "\($num) \($stream) \(.id)" as $key |
  "defect \($key) \($what)" as $bad |
  if $kind != "note" then "\($bad) edited"
  elif ($marks | length) > 1 then "\($bad) duplicate"
  elif $f[2] != "v1" then "\($bad) unsupported-version"
  elif ($f | length) != (if $what == "qa" then 8 else 12 end) or $f[-1] != "-->" or
       $f[1] != "iloop-" + $what or ($f[4] | serial | not) or ($f[4] | length) > 15 or ($f[6] | oid | not)
  then "\($bad) malformed"
  elif $f[3] != ($num | tostring) then "\($bad) wrong-issue"
  elif $what == "qa" then
    if $f[5] | test("\\A(pass|fail|unknown)\\z") then "qa \($key) v1 \($f[4]) \($f[5]) \($f[6])"
    else "\($bad) malformed" end
  elif ($f[5] | serial | not) or ($f[8] | serial | not) then "\($bad) malformed"
  elif $f[7] != $repo then "\($bad) wrong-repo"
  elif ($f[9] | branch | not) or $f[9] == $f[10] or $f[10] != "riper/\($num)" then "\($bad) wrong-branch"
  else "delivery \($key) v1 \($f[4]) \($f[5]) \($f[8]) \($f[6]) \($f[9]) \(.created_at | utc)" end;

# Private projection of a numbered detail GET. Only its comparison verdict
# will reach the snapshot. The current merge state is never delivery evidence.
def detail:
  (.created_at | utc) as $created |
  (if $platform == "glab" then
     [.iid, .web_url, .source_project_id, .target_project_id, .source_branch, .target_branch, .sha]
   else [.number, .html_url, .head.repo.full_name, .base.repo.full_name, .head.ref, .base.ref, .head.sha] end) as $p |
  (if $platform == "glab" then $project else $path end) as $expected |
  if ($p | index(null)) != null or $created == null then "missing-field"
  elif $p[0] != $detail_id or $p[1] != $pull + ($detail_id | tostring) then "wrong-pr"
  elif $p[2] != $expected or $p[3] != $expected then "wrong-repo"
  elif $p[4] != "riper/\($num)" or ($p[5] | branch | not) then "wrong-branch"
  elif ($p[6] | oid | not) then "missing-field"
  elif $platform == "glab" and .diff_refs.head_sha != null and .diff_refs.head_sha != $p[6] then "wrong-sha"
  else "detail \($p[5]) \($p[6]) \($created)" end;

# Only a unique same-repository link can accompany a note. An edit can add a
# link after closure, so compare the original timestamps before rounding.
def note:
  ((.body | type) == "string" and (.updated_at | utc) != null and
   ($stream != "gl-note" or .system == false)) as $known |
  (if $known and .created_at == .updated_at then "note" else "edited" end) as $kind |
  (if (.body | type) == "string" then
    [ .body | split($pull) as $parts | range(1; $parts | length) as $i |
      select($parts[$i-1] | test("(\\A|[[:space:]<(\\[：，。])\\z")) |
      $parts[$i] | match("\\A([1-9][0-9]{0,14})([[:space:]?#)>.,，。】\\]]|\\z)") | .captures[0].string ] | unique
   else [] end) as $links |
  (if $known then empty else "!field" end),
  point($kind; if ($links | length) == 1 then $links[0] else "-" end),
  declaration($kind),
  (if ($links | length) > 1 then candidate($links[]) else empty end);

def related($pr):
  if ($pr | positive) != true then "!field"
  elif .id == null and $platform == "gh" then candidate($pr)
  else point("pr"; $pr) as $row | $row, (if $row == "!field" then candidate($pr) else empty end) end;

def reference($ref):
  if ($ref | type) != "object" then "!field"
  elif $ref.pull_request == null then empty
  elif ($ref.pull_request | type) != "object" or ($ref.number | positive) != true then "!field"
  elif $ref.html_url == null and $ref.repository_url == null and $ref.pull_request.html_url == null then "!field"
  elif ($ref.html_url == null or $ref.html_url == $pull + ($ref.number | tostring)) and
       ($ref.repository_url == null or $ref.repository_url == $api) and
       ($ref.pull_request.html_url == null or $ref.pull_request.html_url == $pull + ($ref.number | tostring))
  then related($ref.number) else empty end;

def timeline:
  if $platform == "gh" then
    if (.event | type) != "string" or .event == "" then "!field"
    elif .event == "closed" then point("close"; "-")
    elif .event == "reopened" then point("reopen"; "-")
    elif .event == "labeled" then phase("add")
    elif .event == "unlabeled" then phase("drop")
    elif .event == "commented" then note
    elif .event == "cross-referenced" then reference(.source.issue)
    else empty end
  elif (.type | type) != "string" or .type == "" then "!field"
  elif .type == "close" then point("close"; "-")
  elif .type == "reopen" then point("reopen"; "-")
  elif .type == "label" then phase(if .body == "1" then "add" elif .body == "" then "drop" else null end)
  elif .type == "comment" then note
  elif .type == "pull_ref" or .type == "issue_ref" or .type == "comment_ref" then reference(.ref_issue)
  else empty end;

def gitlab:
  if $stream == "gl-state" then
    if .state == "closed" then point("close"; "-")
    elif .state == "reopened" then point("reopen"; "-")
    elif .state == "opened" then point("opened"; "-") else "!field" end
  elif $stream == "gl-label" then phase(if .action == "add" then "add" elif .action == "remove" then "drop" else null end)
  elif $stream == "gl-note" then if .system == true then point("system"; "-") else note end
  elif .project_id == null and .web_url == null then "!field"
  elif (.project_id == null or .project_id == $project) and
       (.web_url == null or .web_url == $pull + (.iid | tostring)) then related(.iid)
  else empty end;

# The issue-scoped endpoints need not repeat the target in every item.
# Reject contradictions, while allowing external PRs in reference fields.
def wrong:
  if $platform == "glab" then
    $stream != "gl-mr" and
    ((.project_id != null and .project_id != $project) or
     (.resource_type != null and .resource_type != "Issue") or (.resource_id != null and .resource_id != $id) or
     (.noteable_type != null and .noteable_type != "Issue") or (.noteable_id != null and .noteable_id != $id) or
     (.noteable_iid != null and .noteable_iid != $num))
  else
    ("/issues/" + ($num | tostring)) as $suffix |
    (.issue_url != null and .issue_url != $api + $suffix and .issue_url != $web + $suffix) or
    (.issue.number != null and .issue.number != $num) or (.issue.id != null and .issue.id != $id) or
    (.issue.url != null and .issue.url != $api + $suffix) or
    (.issue.repository.full_name != null and .issue.repository.full_name != $path) or
    (.issue.repository_url != null and .issue.repository_url != $api) or
    ((.event == "commented" or .type == "comment") and .html_url != null and
     (.html_url | split("#")[0]) != $web + $suffix) or
    (.issue.html_url != null and .issue.html_url != $web + $suffix) or .issue.pull_request != null
  end;

if $detail_id != null then detail
elif type != "array" then error("page") else
  "N\(length)",
  (.[] | if type != "object" then "!field"
         elif wrong then error("target")
         # Retain an internal key even for filtered events. They still
         # count toward pagination and can displace a relevant record.
         else (if (.id | positive) then "K\(.id)" else empty end),
              (try (if $platform == "glab" then gitlab else timeline end) catch "!field") end)
end
