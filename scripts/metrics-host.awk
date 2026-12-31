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
    } else if ($1=="duplicate") {
        # Only capture can attest repeated emissions. Replaying the same
        # snapshot rows never adds duplicates or additional deliveries.
        if (NF!=4 || $3!="v1" || !number($4) || length($4)>15) invalid("duplicate")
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
function hostSlot(i,    d,s,f,r,t,label,reason,enabled,hasReceipt,attribution,a,dup) {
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
    split(hRows["started",i],s)
    split(hRows["finish",i],f)
    # Check the whole task, even if the requested time window is narrow.
    if (!s[1]) hNoStart=1
    else if (s[3]!=hScope || s[4]!=hTask || "#" s[5]!="#" hIssue || "#" d[6]!="#" hIssue) hBadTask=1
    if (!f[1] || (i in hAmbiguousFinish)) hNoFinish=1
    t=stamp(d[3])
    if (!inside(t)) { hOutside++; print label,"outside"; return }
    a=(knownAction(d[7]) ? d[7] : "unknown")
    hActions[a]=1
    byAction[a,"registered"]++
    if (!s[1]) {
        byAction[a,"not-started"]++
        hNotStarted++
        if (hasReceipt) hOrphan++
        print label,"not-started",(hasReceipt ? "orphan" : "unconfirmed")
        return
    }
    hTop++
    if (d[4]=="standard") hStandard++
    enabled=(d[9]=="on")
    byAction[a,enabled ? "enabled" : "off"]++
    if (!enabled) hOff++
    if ("duplicate" SUBSEP i in hRows && hasReceipt && !(i in hConflict)) {
        split(hRows["duplicate",i],dup)
        byAction[a,"duplicates"]+=dup[4]
        print "31 duplicate",i,"extra=" dup[4]
    }
    if (!(i in hAmbiguousFinish)) {
        if (f[3]=="interrupted") { hInterrupted++; byAction[a,"interrupted"]++ }
        if (f[3]=="") { hUnfinished++; byAction[a,"unfinished"]++ }
        if (f[4]=="failed" || (enabled && f[4]=="off")) { hFailed++; byAction[a,"capture-failed"]++ }
    }
    label=label " " d[4] " " d[5] " " d[9]
    if (a=="unknown") {
        hUnknown++
        if (enabled) {
            hUnknownOn++
            if (d[5]=="v2") hUnknownBound++
        }
        reason="unknown-action"
    } else if (!supported(d[5],d[7])) { hUnsupported++; reason="unsupported" }
    else {
        hSupported++
        byAction[a,"supported"]++
        if (!enabled) reason="off"
    }
    if (reason) {
        if (reason!="off") byAction[a,reason]++
        if (hasReceipt) hOrphan++
        print label,reason,(hasReceipt ? "orphan" : reason=="unknown-action" ? "unknown" : "excluded")
        return
    }
    hExpected++
    byAction[a,"expected"]++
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
        byAction[a,"missing"]++
        reason=(i in hLate ? "after-cutoff" : "missing-receipt")
        if (d[5]=="v2") commandReason[i]=reason
        print label,"uncovered",reason
        return
    } else if (r[3]!=d[5] || "#" r[4]!="#" d[6] || r[5]!=d[7] || stamp(r[10])<t) {
        hConflict[i]=1
        reason="mismatch"
    }
    if (reason) {
        if (i in hConflict) byAction[a,"conflict"]++
        hUnreliable++
        if (d[5]=="v2") {
            hUnreliableBound++
            commandReason[i]=reason
        }
        print label,reason
        return
    }
    hMatched++
    byAction[a,"matched"]++
    attribution=(d[5]=="v1" ? "unbound-v1" : binding(d,s,r))
    if (attribution=="correct" || (d[5]=="v1" && s[3]==hScope && s[4]==hTask &&
        "#" s[5]=="#" hIssue && "#" d[6]=="#" hIssue && d[8]==r[6])) hMatchedEvent[i]=r[9]
    if (attribution=="correct") { hCorrect++; byAction[a,"attributed"]++ }
    else if (d[5]=="v2") { commandReason[i]=attribution; byAction[a,"misbound"]++ }
    print label,"matched",attribution
}

function reportActions(    keys,n,a,j,k,line,summary,total) {
    n=split("registered supported enabled expected matched attributed off unsupported unknown-action missing duplicates interrupted misbound unfinished capture-failed not-started conflict",keys)
    for (a in hActions) {
        line="06 action " a
        for (j=1; j<=n; j++) {
            k=keys[j]
            line=line " " k "=" (byAction[a,k]+0)
            total[k]+=byAction[a,k]
        }
        print line
    }
    summary="07 window-counts"
    for (j=1; j<=n; j++) summary=summary " " keys[j] "=" (total[keys[j]]+0)
    print summary
}

# Only a separately supplied, completed record can attest the allocator's
# final count. Never synthesize it from the snapshot or the selected window.
function sealReason(    path,line,extra,s) {
    path=ENVIRON["HOST_SEAL"]
    if (!path) return "no-seal"
    if ((getline line < path)!=1 || (getline extra < path)!=0) return "invalid-seal"
    close(path)
    sub(/\r$/,"",line)
    if (split(line,s)!=7 || s[1]!="seal" || s[2]!="v1" || !token(s[3],"s") || !token(s[4],"t") ||
        !number(s[5]) || length(s[6])>15 || (s[6]!="0" && !number(s[6]))) return "invalid-seal"
    if (s[7]!="complete") return "incomplete-seal"
    if (!hScope || hScope=="unknown" || hTask=="unknown") return "missing-scope"
    if (s[3]!=hScope || s[4]!=hTask || "#" s[5]!="#" hIssue) return "wrong-task"
    hSealed=s[6]
    if (hSealed+0!=hCount) return "count-mismatch"
    if (hGap) return hGap
    if (hBadTask) return "wrong-task"
    if (hNoStart) return "not-started"
    if (hNoFinish) return "unfinished"
    return "verified"
}
function completeness(    reason,state) {
    hSealed="unknown"
    reason=sealReason()
    state="unknown"
    if (reason=="verified") state="complete"
    else if (reason~/^(count-mismatch|outside-range|missing-dispatch|conflict)$/) {
        state="conflict"
        if (!hGap) hGap=reason
    }
    print "05 completeness","state=" state,"reason=" reason,"sealed=" hSealed,
        "registered=" hDispatch+0,"rates=" (state=="complete" && !hOutside ? "task" : "window")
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
    completeness()
    reportActions()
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
