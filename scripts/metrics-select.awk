# Input: counted comment projection shared with claim receipts.
# Only expose numeric locators and hints. A heading cannot certify a verdict.
function reject() { invalid=1; exit 1 }
function finish() {
    if (!id) return
    hint = (heading ~ /Verify Report|verify-report/ ? "review" : "note")
    if (heading == "RIPER 认领：Issue #" issue) hint="claim"
    if (heading == "RIPER 释放：Issue #" issue) hint="release"
    print "#", issue, id, hint
}
done { reject() }
NR==1 && /^N[0-9]+$/ { expected=substr($0,2); next }
/^C[1-9][0-9]*$/ && NR>1 {
    finish()
    id=substr($0,2)
    if (seen[id]++) reject()
    count++; heading=""
    next
}
/^B/ && id {
    if (!heading && $0 !~ /^B<!-- iloop-summary /) heading=substr($0,2)
    next
}
/^END$/ { finish(); done=1; next }
{ reject() }
END {
    if (invalid || !done || count+0!=expected) exit 1
    print "ticket", issue, "partial"
}
