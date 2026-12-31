# Window metrics v1. The reader accepts facts, never commands or comment bodies.
# All normal output is deferred until validation completes. Only typed fields
# and numeric evidence locators may reach the report.
function invalid(reason) {
    fatal=1
    print "metrics: " reason " (record " NR ")" > "/dev/stderr"
    exit 2
}
function number(x) { return x ~ /^[1-9][0-9]*$/ }
function inside(t) { return t>=lo && t<hi }
function earlier(a,b) { return a<b ? a : b }
function later(a,b) { return a>b ? a : b }

# BSD date and Git Bash date disagree on input syntax. Count Gregorian days
# explicitly and never use the machine timezone. A missing time is not epoch 0.
function stamp(x,    mask,y,m,d,h,i,s,z,off,k,days,leap) {
    if (x=="?") return -1
    mask=x
    gsub(/[0-9]/,"0",mask)
    if (mask!="0000-00-00T00:00:00Z" && mask!="0000-00-00T00:00:00+00:00" &&
        mask!="0000-00-00T00:00:00-00:00") invalid("expected time with explicit zone")
    y=substr(x,1,4)+0; m=substr(x,6,2)+0; d=substr(x,9,2)+0
    h=substr(x,12,2)+0; i=substr(x,15,2)+0; s=substr(x,18,2)+0
    leap=(y%4==0 && (y%100!=0 || y%400==0))
    if (y<1971 || m<1 || m>12 || d<1 || d>month[m]+(m==2 && leap) ||
        h>23 || i>59 || s>59) invalid("invalid date")
    z=substr(x,20)
    if (z!="Z") {
        off=substr(z,2,2)*60+substr(z,5,2)
        if (off>840 || substr(z,5,2)+0>59 || z=="-00:00") invalid("invalid offset")
        off*=substr(z,1,1)=="-" ? -60 : 60
    }
    y--
    days=(y-1969)*365+int(y/4)-int(y/100)+int(y/400)-477
    for (k=1;k<m;k++) days+=month[k]+(k==2 && leap)
    return ((days+d-1)*24+h)*3600+i*60+s-off
}
BEGIN {
    split("31 28 31 30 31 30 31 31 30 31 30 31",month)
    lo=stamp(ENVIRON["START"]); hi=stamp(ENVIRON["STOP"]); cutoff=stamp(ENVIRON["ASOF"])
    if (lo<0 || hi<=lo || cutoff<hi) invalid("invalid window or cutoff")
}
{ sub(/\r$/,"") }
NF==0 || /^#/ { next }
$1=="snapshot" {
    if (header++ || NF!=5 || $2!="v1" || $3!=ENVIRON["REPO"] ||
        $4!~/^(sample|complete|unknown)$/ || $5!~/^(fixture|history)$/) invalid("snapshot or repository mismatch")
    scope=$4; origin=$5
    next
}
!header { invalid("missing snapshot") }
$1=="ticket" {
    if (NF!=3 || !number($2) || $3!~/^(complete|partial|missing)$/) invalid("ticket")
    if ($2 in tickets && tickets[$2]!=$3) invalid("conflicting ticket scope")
    tickets[$2]=$3
    next
}
$1~/^(stream|point|candidate|basis|pause|trail|qa|delivery|defect)$/ { timelineRead(); next }
$1=="ledger" {
    if (NF!=3 || $2!~/^(complete|unknown)$/ || $3!~/^(full|missing)$/ ||
        (ledger && ledger!=$0)) invalid("call ledger")
    ledger=$0; reliable=($2=="complete"); captured=($3=="full")
    next
}
$1=="event" {
    if (NF!=3 || !number($2) || index($3,SUBSEP)) invalid("event envelope")
    payload[$2 SUBSEP $3]=1
    next
}
$1=="replace" {
    if (NF!=6 || !number($2) || !number($4) || !number($5) || $4==$5 ||
        $3!~/^(review|phase|block|wait|claim|release|enter|close)$/) invalid("replacement")
    old=$3 SUBSEP $2 SUBSEP $4; newkey=$3 SUBSEP $2 SUBSEP $5
    if (old in revisions && revisions[old]!=$0) invalid("conflicting replacement")
    revisions[old]=$0; changed[old]=stamp($6)
    if (changed[old]<0 || (newkey in prior && prior[newkey]!=old)) invalid("ambiguous replacement")
    successor[old]=newkey; prior[newkey]=old
    next
}
{
    if (!number($2) || !number($3) || $4!~/^(read|manual)$/ ||
        $1!~/^(review|phase|wait|block|claim|release|enter|close|call)$/) invalid("fact identity")
    key=$1 SUBSEP $2 SUBSEP $3
    if (key in data && data[key]!=$0) invalid("conflicting evidence key")
    data[key]=$0
    at[key]=stamp($5)
    issue[key]=$2; kind[key]=$1; ref[key]=$3
}
function prepare(    k,j,t) {
    if (!header) invalid("empty input")
    for (k in revisions) {
        j=successor[k]
        if (!(k in data) || !(j in data) || (j in changed && changed[j]<=changed[k]))
            invalid("missing or cyclic revision")
        if (changed[k]<=cutoff) hidden[k]=1
        else hidden[j]=1
    }
    for (k in data) {
        t=issue[k]
        if (!(t in tickets) || tickets[t]=="missing") invalid("fact without readable ticket")
        if (k in hidden || at[k]>cutoff) continue
        active[k]=1
    }
}
function inventory(    k,t) {
    print "00 window", ENVIRON["REPO"], ENVIRON["START"], ENVIRON["STOP"], "asof=" ENVIRON["ASOF"],
          "bounds=[from,to)", "rules=v1 input=v1", scope, origin
    for (t in tickets) {
        nt++; counts[tickets[t]]++
        print "10 ticket", t, tickets[t]
    }
    print "01 sample tickets=" nt+0, "complete=" counts["complete"]+0, "partial=" counts["partial"]+0, "missing=" counts["missing"]+0
    for (k in data) {
        split(data[k],f)
        print "11 fact", issue[k], kind[k], ref[k], f[4], (at[k]>cutoff ? "?" : f[5]),
              (k in hidden ? "revision-excluded" : at[k]>cutoff ? "after-cutoff" : "available"),
              (k in prior ? "replaces=" ref[prior[k]] : "-")
    }
}
END {
    if (fatal) exit 2
    if (hostInput) exit
    prepare()
    timelines()
    facts()
    coverage()
    inventory()
}
