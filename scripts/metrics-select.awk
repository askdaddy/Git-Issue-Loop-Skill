# Input: counted comment projection shared with claim receipts.
# Only expose numeric locators and hints. A heading cannot certify a verdict.
function reject() { invalid=1; exit 1 }
function finish() {
    if (!id) return
    hint = (heading ~ /Verify Report|verify-report/ ? "review" : "note")
    if (heading == "RIPER 认领：Issue #" issue) hint="claim"
    if (heading == "RIPER 释放：Issue #" issue) hint="release"
    print "#", issue, id, hint
    if (hint=="note" || hint=="review") return
    # Never guess a legacy pair. Only an exact, confirmed anonymous audit
    # provides both endpoints' join key. This is not a release credential.
    mask=substr(line[4],length("- 时间戳（UTC）：")+1)
    dateText=mask
    gsub(/[0-9]/,"0",mask)
    key=substr(line[6],length("- 认领号：")+1)
    if (n==7 && line[1]==heading && line[2]=="" && line[3]=="- 动作：" hint &&
        mask=="0000-00-00T00:00:00Z" && line[4]=="- 时间戳（UTC）：" dateText &&
        (line[5]=="- 分支：unknown" || line[5]=="- 分支：riper/" issue) &&
        length(key)==34 && key~/^c-[a-f0-9]+$/ && line[6]=="- 认领号：" key &&
        line[7]=="- 标签：" (hint=="claim" ? "claimed" : "unclaimed"))
        print hint,issue,id,"read",dateText,key
    else print hint,issue,id,"read","?","?"
}
done { reject() }
NR==1 && /^N[0-9]+$/ { expected=substr($0,2); next }
/^C[1-9][0-9]*$/ && NR>1 {
    finish()
    id=substr($0,2)
    if (seen[id]++) reject()
    count++; heading=""; n=0
    next
}
/^B/ && id {
    if (++n<=7) line[n]=substr($0,2)
    if (!heading && $0 !~ /^B<!-- iloop-summary /) heading=substr($0,2)
    next
}
/^END$/ { finish(); done=1; next }
{ reject() }
END {
    if (invalid || !done || count+0!=expected) exit 1
    print "ticket", issue, "partial"
}
