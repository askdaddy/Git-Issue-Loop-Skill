# Read one task's anonymous host snapshot before the legacy metrics.awk rules.
# COUNT comes from the dispatch allocator, never from the rows or receipts.
BEGIN { hostInput=1 }
function hostId(x,p) { return x=="unknown" || token(x,p) }
function hostRole(x) { return x ~ /^(planner|reviewer|developer|unknown)$/ }
function hostTime(x) {
    if (x !~ /Z$/) invalid("host time")
    return stamp(x)
}
{
    sub(/\r$/,"")
    if (!NF) next
    if ($1=="host") {
        # Keep counters within awk's exact integer range.
        if (NR!=1 || NF!=6 || $2!="v1" || !hostId($3,"s") || !hostId($4,"t") ||
            !number($5) || length($6)>15 || ($6!="0" && !number($6))) invalid("host scope")
        hScope=$3; hTask=$4; hIssue=$5; hCount=$6+0
        next
    }
    if (!number($2) || length($2)>15) invalid("host slot")
    if ($1=="dispatch") {
        if (NF!=11 || $4!~/^(standard|direct|inherited)$/ || $5!=($4=="direct" ? "v1" : "v2") ||
            !number($6) || $7!~/^[a-zA-Z][a-zA-Z0-9_.-]*$/ || !hostRole($8) ||
            $9!~/^(on|off)$/ || !hostId($10,"r") || !hostId($11,"r")) invalid("dispatch")
        hostTime($3)
    } else if ($1=="started") {
        if (NF!=5 || !hostId($3,"s") || !hostId($4,"t") || !number($5)) invalid("started")
    } else if ($1=="finish") {
        if (NF!=4 || $3!~/^(completed|interrupted)$/ || $4!~/^(reliable|failed|off)$/) invalid("finish")
    } else if ($1=="receipt") {
        if (NF!=10 || $3!~/^v[12]$/ || (!number($4) && $4!="unknown") ||
            $5!~/^[a-zA-Z][a-zA-Z0-9_.-]*$/ || !hostRole($6) || !hostId($7,"r") ||
            !hostId($8,"r") || !token($9,"e")) invalid("receipt")
        if (hostTime($10)>cutoff) { hLate[$2]=1; next }
        if ($9 in hOwner && hOwner[$9]!=$2) hConflict[hOwner[$9]]=hConflict[$2]=1
        hOwner[$9]=$2
    } else invalid("host record")
    hSlots[$2]=1
    hKey=$1 SUBSEP $2
    if (hKey in hRows && hRows[hKey]!=$0) {
        hConflict[$2]=1
        if ($1=="dispatch" || $1=="started") hUnclear[$2]=1
        if ($1=="finish") hAmbiguousFinish[$2]=1
    }
    hRows[hKey]=$0
    next
}

# Receipt matching is independent of identity. A missing or incorrect run is
# still a delivered terminal, but can never certify the task binding.
function binding(d,s,r) {
    if (s[3]!=hScope || s[3]=="unknown") return "wrong-scope"
    if (s[4]!=hTask || s[4]=="unknown") return "wrong-task"
    if ("#" s[5]!="#" hIssue || "#" d[6]!="#" hIssue) return "wrong-issue"
    if (d[8]=="unknown" || r[6]!=d[8]) return "wrong-role"
    if (d[10]=="unknown" || r[7]=="unknown") return "missing-run"
    if (r[7]!=d[10]) return "wrong-run"
    if (r[8]!=d[11] || r[8]==r[7]) return "wrong-previous"
    return "correct"
}
function hostSlot(i,    d,s,f,r,t,label,reason,enabled,hasReceipt,attribution) {
    label="30 slot " i
    hasReceipt=("receipt" SUBSEP i in hRows)
    if (!("dispatch" SUBSEP i in hRows)) {
        if (hasReceipt) hOrphan++
        print label,"missing-dispatch",(hasReceipt ? "orphan" : "incomplete")
        return
    }
    hDispatch++
    if (i in hUnclear) {
        hAmbiguous++
        print label,"conflict"
        return
    }
    split(hRows["dispatch",i],d)
    t=stamp(d[3])
    if (!inside(t)) { hOutside++; print label,"outside"; return }
    if (!("started" SUBSEP i in hRows)) {
        hNotStarted++
        if (hasReceipt) hOrphan++
        print label,"not-started",(hasReceipt ? "orphan" : "unconfirmed")
        return
    }
    split(hRows["started",i],s)
    split(hRows["finish",i],f)
    hTop++
    if (d[4]=="standard") hStandard++
    enabled=(d[9]=="on")
    if (!enabled) hOff++
    if (!(i in hAmbiguousFinish)) {
        if (f[3]=="interrupted") hInterrupted++
        if (f[3]=="") hUnfinished++
        if (f[4]=="failed" || (enabled && f[4]=="off")) hFailed++
    }
    label=label " " d[4] " " d[5] " " d[9]
    if (!knownAction(d[7])) {
        hUnknown++
        if (enabled) {
            hUnknownOn++
            if (d[5]=="v2") hUnknownBound++
        }
        reason="unknown-action"
    } else if (!supported(d[5],d[7])) { hUnsupported++; reason="unsupported" }
    else {
        hSupported++
        if (!enabled) reason="off"
    }
    if (reason) {
        if (hasReceipt) hOrphan++
        print label,reason,(hasReceipt ? "orphan" : reason=="unknown-action" ? "unknown" : "excluded")
        return
    }
    hExpected++
    hMatchedEvent[i]=""
    if (d[5]=="v2") {
        hRequired++
        commandReason[i]=""
    }
    split(hRows["receipt",i],r)
    if (i in hConflict) reason="conflict"
    else if (f[3]=="") reason="unfinished"
    else if (f[3]=="interrupted") reason="interrupted"
    else if (f[4]!="reliable") reason="capture-failed"
    else if (!hasReceipt) {
        reason=(i in hLate ? "after-cutoff" : "missing-receipt")
        if (d[5]=="v2") commandReason[i]=reason
        print label,"uncovered",reason
        return
    } else if (r[3]!=d[5] || "#" r[4]!="#" d[6] || r[5]!=d[7] || stamp(r[10])<t) {
        hConflict[i]=1
        reason="mismatch"
    }
    if (reason) {
        hUnreliable++
        if (d[5]=="v2") {
            hUnreliableBound++
            commandReason[i]=reason
        }
        print label,reason
        return
    }
    hMatched++
    attribution=(d[5]=="v1" ? "unbound-v1" : binding(d,s,r))
    if (attribution=="correct" || (d[5]=="v1" && s[3]==hScope && s[4]==hTask &&
        "#" s[5]=="#" hIssue && "#" d[6]=="#" hIssue && d[8]==r[6])) hMatchedEvent[i]=r[9]
    if (attribution=="correct") hCorrect++
    else if (d[5]=="v2") commandReason[i]=attribution
    print label,"matched",attribution
}

function hostRate(name,n,d,gap,uncertain,    reason) {
    n+=0; d+=0
    reason=(hGap ? hGap : gap ? "unknown-action" : "")
    if (reason) print "02 rate",name,"numerator=" n,"denominator=unknown observed=" d,"unknown:" reason
    else {
        if (!d) reason="no-eligible-calls"
        else if (uncertain) reason="unreliable-evidence"
        else if (hOrphan && (name=="delivery" || name=="attribution")) reason="orphan"
        print "02 rate",name,"numerator=" n,"denominator=" d,(reason ? "unknown:" reason : n "/" d)
    }
}
END {
    if (fatal) exit 2
    for (i in hSlots) {
        if (i+0>hCount) hExtra++
        hostSlot(i)
    }
    for (i in hConflict) hConflicts++
    for (i in hLate) hAfter++
    hMissing=hCount-hDispatch
    if (!hScope || hScope=="unknown" || hTask=="unknown") hGap="missing-scope"
    else if (hExtra) hGap="outside-range"
    else if (hMissing) hGap="missing-dispatch"
    else if (hAmbiguous) hGap="conflict"
    else if (hNotStarted) hGap="not-started"
    reportCommands()
    if (timed) {
        for (i in hMatchedEvent) timingSlot(i,hIssue,hGap ? "" : hMatchedEvent[i])
        timingTotals()
    }
    # Report gap starts without iterating over an untrusted, possibly sparse COUNT.
    if (hMissing>0) {
        if (!(1 in hSlots)) print "30 slot 1 missing-dispatch gap-start"
        for (i in hSlots) if (i+0<hCount && !(i+1 in hSlots)) print "30 slot",i+1,"missing-dispatch gap-start"
    }
    print "00 window host=v1 scope=task",ENVIRON["START"],ENVIRON["STOP"],"asof=" ENVIRON["ASOF"],"bounds=[from,to)"
    print "01 host slots=" (hScope ? hCount : "unknown"),"missing-dispatch=" (hScope && !hExtra ? hMissing : "unknown"),
        "outside-range=" hExtra+0,"not-started=" hNotStarted+0,"outside=" hOutside+0,
        "unsupported=" hUnsupported+0,"unknown-action=" hUnknown+0,"off=" hOff+0,
        "interrupted=" hInterrupted+0,"unfinished=" hUnfinished+0,"capture-failed=" hFailed+0,
        "orphan=" hOrphan+0,"conflict=" hConflicts+0,"after-cutoff=" hAfter+0,"unbound-v1=" hExpected-hRequired
    hostRate("entry",hStandard,hTop)
    hostRate("enabled",hExpected,hSupported,hUnknown)
    hostRate("delivery",hMatched,hExpected,hUnknownOn,hUnreliable)
    hostRate("attribution",hCorrect,hRequired,hUnknownBound,hUnreliableBound)
}
