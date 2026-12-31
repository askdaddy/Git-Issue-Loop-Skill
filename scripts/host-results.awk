# Optional task-local observations. Validate at collection, export and replay.
# Never copy arbitrary strings (including checkpoints) from a provider.
function resultCode(x) {
    return x=="unknown" || (x~/^(0|[1-9][0-9]?[0-9]?)$/ && x+0<=255)
}
function resultRow() {
    if ($2!~/^[1-9][0-9]*$/ || length($2)>15 || $3!="v1" || !token($4,"s") ||
        !token($5,"t") || $6!~/^[1-9][0-9]*$/ || !supported("v2",$7) ||
        $8!~/^(planner|developer|reviewer)$/ || !token($9,"r") ||
        ($10!="unknown" && !token($10,"r"))) return 0
    if ($1=="process") return NF==11 && resultCode($11)
    return $1=="outcome" && NF==18 && token($11,"e") &&
        $12~/^(success|failed|partial|denied)$/ && resultCode($13) &&
        resultCode($14) && verifiedValue($15) && resultCode($16) && verifiedValue($17) &&
        $18~/^(unknown|available|withheld|matched)$/ &&
        (primaryWrite($7) || $14=="unknown") &&
        (claimWrite($7) || ($16=="unknown" && $17=="unknown" && $18=="unknown"))
}

# Old v2 events lack the four write-specific fields. Missing never means zero.
function eventOutcome(    row) {
    if (ev["schema"]!="iloop.runtime.v2") return
    row="outcome " capture_slot " v1 " capture_scope " " capture_task \
        " " ev["issue"] " " ev["action"] " " ev["role"] " " ev["run_id"] \
        " " ev["previous_run_id"] " " ev["event_id"] " " ev["result"] " " ev["exit_code"]
    if ("write_exit_code" in ev)
        row=row " " ev["write_exit_code"] " " ev["verification"] " " ev["audit_exit_code"] \
            " " ev["audit_verification"] " " ev["claim_ref_state"]
    else row=row " unknown " ev["verification"] " unknown unknown unknown"
    $0=row
    if (resultRow()) print row
}

result_export!="" {
    if (NR!=1 || !resultRow() || $1!=result_export || "#" $2!="#" result_slot) exit 2
    $1=$1
    print
    next
}
END { if (result_export!="" && NR!=1) exit 2 }

# Keep extension damage local. Never create a dispatch or a receipt here.
hostInput && ($1=="results" || $1=="process" || $1=="outcome") {
    sub(/\r$/,"")
    haveResults=1
    if ($1=="results") {
        if (NF==2 && $2=="v1") resultHeader=1
        else badHeader=1
    } else if ($2!~/^[1-9][0-9]*$/ || length($2)>15) unassignedResult++
    else {
        resultSeen[$2]=1
        resultKey=$1 SUBSEP $2
        $1=$1
        if (!resultRow()) resultInvalid[resultKey]=1
        else if (resultKey in resultRows && resultRows[resultKey]!=$0) resultConflict[resultKey]=1
        else resultRows[resultKey]=$0
    }
    next
}

# Scope and dispatch are checked for both independent sources. Only a
# correctly attributed, in-time receipt can authorize the event projection.
function resultSource(kind,i,d,s,row,    key) {
    key=kind SUBSEP i
    if (resultInvalid[key]) return "invalid-" kind
    if (resultConflict[key]) return "conflicting-" kind
    if (!(key in resultRows)) return "missing-" kind
    split(resultRows[key],row)
    if (row[4]!=hScope || row[5]!=hTask || "#" row[6]!="#" hIssue ||
        s[3]!=hScope || s[4]!=hTask || "#" s[5]!="#" hIssue ||
        "#" d[6]!="#" hIssue || row[7]!=d[7] || row[8]!=d[8] ||
        row[9]!=d[10] || row[10]!=d[11]) return "misbound-" kind
    if (kind=="outcome" && row[11]!=hMatchedEvent[i]) return "wrong-event"
    return ""
}
function commandSlot(i,    d,s,p,e,pr,er,why,rc,verdict,action,fields) {
    split(hRows["dispatch",i],d)
    split(hRows["started",i],s)
    action=d[7]
    why=commandReason[i]
    if (!resultHeader || badHeader) why="invalid-results-header"
    else if (i+0>hCount) why="outside-range"
    else {
        pr=resultSource("process",i,d,s,p)
        if (!why) er=resultSource("outcome",i,d,s,e)
    }
    rc=(!pr && p[11]!="" ? p[11] : "unknown")
    verdict="unknown"
    if (!why && !er) {
        # Raw write and audit return codes are observations, not final codes.
        fields=" result=" e[12] " exit_code=" e[13] \
            " write_exit_code=" (primaryWrite(action) ? e[14] : "na") \
            " verification=" (action~/^(guard|issue\.get\.strict|integration\.pr-(list|view))$/ ? "na" : e[15]) \
            " audit_exit_code=" (claimWrite(action) ? e[16] : "na") \
            " audit_verification=" (claimWrite(action) ? e[17] : "na") \
            " claim_ref_state=" (claimWrite(action) ? e[18] : "na")
        if (pr) why=pr
        else if (rc=="unknown" || e[13]=="unknown") why="unknown-exit"
        else if (rc!=e[13]) why="exit-conflict"
        else if ((rc==0)!=(e[12]=="success")) why="result-conflict"
        else verdict=e[12]
    } else if (!why) why=er
    commandCount[verdict]++
    print "33 command",i,action,verdict,"process_exit_code=" rc fields (why ? " reason=" why : "")
}
function reportCommands(    i,den,rate,gap) {
    if (!haveResults) {
        print "04 commands unknown:no-results"
        return
    }
    for (i in resultSeen) if (!(i in commandReason)) unassignedResult++
    for (i in commandReason) commandSlot(i)
    den=hRequired+0
    gap=(hGap ? hGap : hUnknownBound ? "unknown-action" : "")
    if (gap) rate="unknown:" gap
    else if (!den) rate="unknown:no-eligible-calls"
    else if (!resultHeader || badHeader) rate="unknown:invalid-results-header"
    else rate=(commandCount["success"]+0) "/" den
    print "04 commands applicable=" (gap ? "unknown" : den), "observed=" den,
        "known=" den-commandCount["unknown"], "unknown=" commandCount["unknown"]+0,
        "success=" commandCount["success"]+0, "failed=" commandCount["failed"]+0,
        "partial=" commandCount["partial"]+0, "denied=" commandCount["denied"]+0,
        "unassigned=" unassignedResult+0, "success_share=" rate
}
