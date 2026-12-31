# Optional extension shared by the ledger and host readers. No timing
# record creates a slot or changes receipt validity.
function timingRow() {
    return NF==7 && $1=="timing" && $2~/^[1-9][0-9]*$/ && $3=="v1" &&
           $4~/^[1-9][0-9]*$/ && token($5,"e") && $6=="mono-ms" &&
           length($7)<=15 && $7~/^(0|[1-9][0-9]*|no-clock|reset|negative|invalid)$/
}
export_slot!="" {
    if (NR!=1 || !timingRow() || "#" $2!="#" export_slot) exit 2
    print $1,$2,$3,$4,$5,$6,$7
    next
}
END { if (export_slot!="" && NR!=1) exit 2 }
$1=="timings" || $1=="timing" {
    sub(/\r$/, "")
    timed=1
    if ($1=="timings") {
        if (NF!=2 || $2!="v1") timeBad++
    } else if ($2!~/^[1-9][0-9]*$/ || length($2)>15) timeBad++
    else {
        $1=$1
        if (!timingRow()) timeError[$2]="invalid"
        else if (($2 in samples) && samples[$2]!=$0) timeConflict[$2]=1
        else samples[$2]=$0
    }
    next
}
function timingSlot(id,ticket,eid,    f,reason) {
    if (!timed) return
    timeTotal++
    timeSeen[id]=1
    if (!eid) reason="unverified-terminal"
    else if (timeConflict[id]) reason="conflict"
    else if (id in timeError) reason="invalid"
    else if (!(id in samples)) reason="missing"
    else {
        split(samples[id],f)
        if ("#" f[4]!="#" ticket || f[5]!=eid) reason="mismatch"
        else if (f[7]!~/^[0-9]+$/) reason=f[7]
    }
    if (reason) print "32 timing",id,"unknown",reason
    else {
        timeValid++
        print "32 timing",id,f[7] "ms"
    }
}
function timingTotals(    id) {
    if (!timed) return
    for (id in samples) if (!(id in timeSeen)) timeBad++
    for (id in timeError) if (!(id in timeSeen) && !(id in samples)) timeBad++
    print "03 duration host-command source=python-monotonic unit=ms precision=1ms startup=included",
          "total=" timeTotal+0,"valid=" timeValid+0,"unknown=" timeTotal-timeValid,"unassigned=" timeBad+0
}
