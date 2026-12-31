# Only the typed timeline projection is accepted. An attached declaration
# cannot supply its own timestamp, note ID provenance or closure ID.
function fullSHA(value) {
    return (length(value)==40 || length(value)==64) && value~/^[0-9a-f]+$/
}
function readDeclaration(k) {
    if ($3!~/^(gh|tea|gl-note)$/ || !number($4)) invalid("declaration source")
    if ($1=="defect") {
        if (NF!=6 || $5!~/^(qa|delivery|both)$/ ||
            $6!~/^(malformed|edited|duplicate|wrong-issue|wrong-repo|wrong-branch|unsupported-version)$/)
            invalid("declaration defect")
    } else {
        if ($5!="v1" || !number($6) || length($6)>15) invalid("declaration version or round")
        if ($1=="qa") {
            if (NF!=8 || $7!~/^(pass|fail|unknown)$/ || !fullSHA($8)) invalid("qa declaration")
        } else if (NF!=10 || !number($7) || !number($8) || !fullSHA($9) ||
                   $10!~/^(verified|wrong-repo|wrong-pr|wrong-branch|wrong-sha|missing-pr|late-pr|missing-field)$/)
            invalid("delivery declaration")
    }
    if (k in declRow && declRow[k]!=$0) declRow[k]="defect " $2 " " $3 " " $4 " both conflict"
    else declRow[k]=$0
}

# A failed review alone is not rework. Require a unique return to Plan
# before the next review, without crossing a close/reopen boundary.
function returnToPlan(t,k,stop,    j,found) {
    for (j in tlState)
        if (issue[j]==t && tlTime[j]>=tlTime[k] && tlTime[j]<stop) stop=tlTime[j]
    for (j in tlLabel) {
        if (issue[j]!=t || tlKind[j]!="add" || tlValue[j]!="plan") continue
        if (tlTime[j]<=tlTime[k] || tlTime[j]>=stop) continue
        if (found) return "?"
        found=tlDate[j]
    }
    return (found ? found : "?")
}

function prepareDeclarations(    k,t,f,part,r,i,j,prev,stop,when,key) {
    for (k in declRow) {
        split(declRow[k],f); t=f[2]
        if ((k in tlPoint) && tlTime[k]>cutoff) continue
        declared[t]=hasDeclarations=1
        if (!(k in tlPoint) || tlKind[k]!~/^(note|edited)$/) {
            missingNote[t]=1
            ambiguous[t]=1
            continue
        }
        part=(f[1]=="defect" ? f[5] : f[1])
        declPart[k]=part
        if (tlKind[k]=="edited") declError[k]="edited"
        else if (f[1]=="defect") declError[k]=f[6]
        if (part=="delivery") continue
        if (declError[k]) { ambiguous[t]=1; continue }
        r=f[6]; structuredQA[t]=1
        if ((t,r) in qaRound) {
            qaRound[t,r]=""
            ambiguous[t]=1
        } else qaRound[t,r]=k
        qaCount[t]++
    }
    # A delivery referring to an absent review exposes an incomplete QA
    # history, even when the observed rounds are a contiguous prefix.
    for (k in declPart) if (declPart[k]=="delivery" && !declError[k]) {
        split(declRow[k],f); t=f[2]
        j=t SUBSEP f[3] SUBSEP f[7]
        if (qaRound[t,f[6]]!=j) ambiguous[t]=1
    }
    # Never promote the ticket as a whole. This chain justifies QA metrics
    # only, and cannot fill unrelated holes in the historical snapshot.
    for (k in active) if (kind[k]=="review" && structuredQA[issue[k]]) {
        t=issue[k]
        if (!(t in manualQA) || at[k]<manualQA[t]) manualQA[t]=at[k]
    }
    for (t in structuredQA) {
        if (tlGap[t] || t in manualQA) { ambiguous[t]=1; continue }
        prev=0
        for (i=1;i<=qaCount[t];i++) {
            k=qaRound[t,i]
            if (!k || declError[k]) { ambiguous[t]=1; continue }
            if (tlTime[k]<=prev) ambiguous[t]=1
            prev=tlTime[k]
            split(declRow[k],f)
            j=qaRound[t,i+1]
            stop=(j ? tlTime[j] : cutoff+1)
            when=(f[7]=="fail" ? returnToPlan(t,k,stop) : "none")
            key="review" SUBSEP t SUBSEP ref[k]
            data[key]="review " t " " ref[k] " read " tlDate[k] " " i " " f[7] " " when
            active[key]=1; kind[key]="review"; issue[key]=t; ref[key]=ref[k]; at[key]=tlTime[k]
        }
    }
}

# Select by cycle and explicit identifiers, never by link order. Keep a
# late delivery in its own cycle so the caller can report a proven deviation.
function cycleEvidence(t,x,out,    left,right,j,u,n,seen,d,q,f,g,problem) {
    if (missingNote[t]) { out["why"]="missing-note"; return 1 }
    left=0; right=cutoff+1
    for (j in tlState) {
        if (issue[j]!=t || tlKind[j]!="reopen") continue
        u=tlTime[j]
        if (u==x) { out["why"]="ambiguous-cycle"; return 1 }
        if (u<x) left=later(left,u)
        else right=earlier(right,u)
    }
    for (j in declPart) {
        if (issue[j]!=t || tlTime[j]<left || tlTime[j]>right) continue
        seen=1
        if (tlTime[j]==left || tlTime[j]==right) problem="ambiguous-cycle"
        if (declPart[j]!="qa") { n++; d=j }
    }
    if (!seen) return 0
    if (problem) out["why"]=problem
    else if (!n) out["why"]="no-delivery"
    else if (n>1) out["why"]="conflicting-delivery"
    else {
        out["note"]=ref[d]
        if (declError[d]) out["why"]=declError[d]
        else {
            split(declRow[d],f)
            out["round"]=f[6]; out["qa"]=f[7]; out["pr"]=f[8]; out["sha"]=f[9]
            q=t SUBSEP tlSource(t,"note") SUBSEP f[7]
            if (f[10]!="verified") out["why"]=f[10]
            else if (!(q in declPart) || declPart[q]!="qa") out["why"]="missing-qa"
            else if (declError[q]) out["why"]=declError[q]
            else if (tlTime[q]<=left || tlTime[q]>=right) out["why"]="wrong-cycle"
            else if (tlTime[q]>=tlTime[d]) out["why"]="unproven-order"
            else {
                split(declRow[q],g)
                if (g[6]!=f[6]) out["why"]="wrong-round"
                else if (g[7]!="pass") out["why"]="qa-not-passed"
                else if ("#" g[8]!="#" f[9]) out["why"]="wrong-sha"
                else out["why"]=qaHistory(t,q,later(x,tlTime[d]),f[6])
            }
        }
    }
    return 1
}

# Check only the prefix applicable at this opportunity. Later QA on a
# reopened ticket must not supply missing rounds or supersede this decision.
function qaHistory(t,q,limit,r,    j,count,i,prev,order,f) {
    if ((t in manualQA) && manualQA[t]<=limit) return "mixed-qa"
    for (j in declPart) {
        if (issue[j]!=t || declPart[j]=="delivery" || tlTime[j]>limit) continue
        if (declError[j]) return "conflicting-qa"
        split(declRow[j],f)
        if (f[6] in order) return "conflicting-qa"
        order[f[6]]=j
        count++
    }
    if (count>r) return "stale-qa"
    if (count<r) return "missing-round"
    for (i=1;i<=count;i++) {
        j=order[i]
        if (!j) return "missing-round"
        if (tlTime[j]<=prev) return "unproven-order"
        prev=tlTime[j]
    }
    return ""
}
