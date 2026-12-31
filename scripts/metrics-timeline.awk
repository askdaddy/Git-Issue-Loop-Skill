# Timeline inputs extend the existing snapshot. No provider payload or free
# text may pass this boundary. The ticket's QA completeness is independent.
function timelineRead(    t,s,k,a,v,p) {
    t=$2; s=$3
    if (!number(t)) invalid("timeline ticket")
    tlTicket[t]=1
    $1=$1
    if ($1=="trail") {
        if (NF!=3 || $3!="full") invalid("trail")
        tlFull[t]=1
        return
    }
    if ($1=="basis") {
        if (NF!=5 || !number($3) || !number($4) || (!number($5) && $5!="upstream")) invalid("basis")
        k=t SUBSEP $3
        if (k in tlBasis && tlBasis[k]!=$0) invalid("conflicting basis")
        tlBasis[k]=$0
        return
    }
    if ($1=="pause") {
        if (NF!=4 || ($3!="?" && !number($3)) || ($4!="?" && !number($4)) ||
            ($3=="?" && $4=="?")) invalid("pause link")
        tlPause[$0]=t
        return
    }
    if (s!~/^(gh|tea|gl-state|gl-label|gl-note|gl-mr)$/) invalid("timeline source")
    p=(s~/^gl-/ ? "gl" : s)
    if (t in tlProvider && p!=tlProvider[t]) invalid("mixed providers")
    tlProvider[t]=p
    k=t SUBSEP s
    if ($1~/^(qa|delivery|defect)$/) {
        readDeclaration(k SUBSEP $4)
        return
    }
    if ($1=="stream") {
        if (NF!=7 || (!number($4) && $4!="0") || $5!~/Z$/ || $6!~/^(complete|partial|missing)$/ ||
            $7!~/^(ok|unavailable|page|field)$/ || ($6=="complete")!=($7=="ok") ||
            ($6=="complete" && $4=="0")) invalid("stream")
        if (k in tlStream && tlStream[k]!=$0) invalid("conflicting stream")
        tlObserved[k]=stamp($5); tlStream[k]=$0
        tlComplete[k]=($6=="complete")
        return
    }
    if ($1=="candidate") {
        if (NF!=4 || !number($4)) invalid("candidate")
        tlCandidate[$0]=1
        return
    }
    if (NF!=7 || !number($4) || $5!~/Z$/) invalid("point")
    a=$6; v=$7
    if (a=="add" || a=="drop") {
        if (v!~/^(research|innovation|plan|execute|review|blocked|verified)$/ ||
            (p=="gl" && s!="gl-label")) invalid("timeline label")
    } else if (a=="close" || a=="reopen") {
        if (v!="-" || (p=="gl" && s!="gl-state")) invalid("timeline state")
    } else if (a=="system") {
        if (s!="gl-note" || v!="-") invalid("system note")
    } else if (a=="note" || a=="edited") {
        if ((v!="-" && !number(v)) || (p=="gl" && s!="gl-note")) invalid("timeline note")
    } else if (a!="pr" || !number(v) || (p=="gl" && s!="gl-mr")) invalid("timeline kind")
    k=k SUBSEP $4
    if (k in tlPoint && tlPoint[k]!=$0) invalid("conflicting point")
    tlPoint[k]=$0; tlTime[k]=stamp($5)
}
function tlSource(t,part) { return tlProvider[t]=="gl" ? "gl-" part : tlProvider[t] }
function tlNote(t,id,    k) {
    k=t SUBSEP tlSource(t,"note") SUBSEP id
    return tlKind[k]=="note" ? k : ""
}
# The attestation identifies the earliest applicable, verified delivery for
# exactly this closure. Neither a PR link nor its subsequent merge is proof.
function tlClose(t,k,    link,b,h,x,c,u,state,why,j,lastClose,lastOpen,proof,mode) {
    link=tlBasis[t,ref[k]]; split(link,b)
    x=tlTime[k]
    mode=(link ? "manual" : "unknown")
    if (declared[t] && cycleEvidence(t,x,proof)) {
        mode="structured"
        if (link && (b[4]!=proof["note"] || b[5]!=proof["pr"])) proof["why"]="conflicting-basis"
        b[4]=proof["note"]; b[5]=proof["pr"]
    }
    h=tlNote(t,b[4]); c=tlTime[h]
    state="unknown"
    if (!inside(x)) { state="excluded"; why="outside" }
    else if (tlGap[t]) why="incomplete-source"
    else if (proof["why"]) why=proof["why"]
    else if (mode=="unknown") why="no-basis"
    else if (!h) why="unverified-note"
    else if (mode=="manual" && "#" (b[5]=="upstream" ? "-" : b[5]) != "#" tlValue[h]) why="wrong-reference"
    else if (c==x) why="unproven-order"
    else {
        for (j in tlState) {
            if (issue[j]!=t || j==k) continue
            u=tlTime[j]
            if (u==x || (earlier(c,x)<=u && u<=later(c,x))) why="ambiguous-cycle"
            if (u<x && tlKind[j]=="close") lastClose=later(lastClose,u)
            if (u<x && tlKind[j]=="reopen") lastOpen=later(lastOpen,u)
        }
        if (lastClose && lastClose>=lastOpen) why="ambiguous-cycle"
        if (!why) {
            state=(c<x ? "yes" : "no")
            why=(c<x ? "prior-evidence" : "confirmed-deviation")
        }
    }
    print "14 closure",t,tlSource(t,"state"),ref[k],"basis=" (b[4] ? b[4] : "?"),
          "reference=" (b[5] ? b[5] : "?"),"source=" tlSource(t,"note"),state,why
    print "16 delivery",t,ref[k],"mode=" mode,"note=" (b[4] ? b[4] : "?"),
          "qa=" (proof["qa"] ? proof["qa"] : "?"),"round=" (proof["round"] ? proof["round"] : "?"),
          "pr=" (b[5] ? b[5] : "?"),"sha=" (proof["sha"] ? proof["sha"] : "?"),state,why
    classify("close","opportunity",t "/" ref[k],state,why)
}
# Feed only linked, typed intervals into the same clipping, union and
# precedence rules as the original v1 facts. Never close a gap at ASOF.
function tlInterval(t,metric,a,b,name,uncertain,    k,start,end) {
    k=metric SUBSEP (a ? a : b)
    start=(a ? tlDate[a] : "?"); end=(b ? tlDate[b] : "?")
    issue[k]=t; kind[k]=metric; ref[k]=ref[a ? a : b]
    active[k]=1; at[k]=stamp(start)
    data[k]=metric " " t " " ref[k] (metric=="wait" ? " manual " : " read ") start " " end
    if (metric=="phase") data[k]=data[k] " " name " " (tlFull[t] && !tlGap[t] && !tlBroken[t] && !uncertain ? "full" : "partial")
    if (metric=="wait") data[k]=data[k] " - - -"
    print "15 span",t,metric,(name ? name : "-"),(a ? ref[a] : "?"),(b ? ref[b] : "?")
}
# Count links after resolving the cutoff, independent of snapshot order.
# Keep an in-scope start with a future end as an open wait.
function tlPauseIndex(    row,t,f,k) {
    for (row in tlPause) {
        t=tlPause[row]; split(row,f)
        k=t SUBSEP tlSource(t,"note") SUBSEP f[3]
        if (k in tlTime && tlTime[k]>cutoff) {
            delete tlPause[row]
            continue
        }
        if (f[3]!="?") tlUsed[t,f[3]]++
        if (f[4]!="?") tlUsed[t,f[4]]++
    }
}
function tlPauses(t,    row,f,a,b) {
    for (row in tlPause) if (tlPause[row]==t) {
        split(row,f)
        a=tlNote(t,f[3]); b=tlNote(t,f[4])
        if ((a && tlUsed[t,f[3]]!=1) || (b && tlUsed[t,f[4]]!=1) ||
            (a && b && tlTime[b]<=tlTime[a])) {
            tlBroken[t]=1
            print "15 pause",t,f[3],f[4],"ambiguous"
        } else if (!a && !b) {
            tlBroken[t]=1
            print "15 pause",t,f[3],f[4],"unknown-endpoints"
        } else tlInterval(t,"wait",a,b)
    }
}
# Pair transitions in platform time, never numeric ID order. A repeated
# start or indistinguishable transitions cannot establish a closed span.
function tlLabels(t,    n,k,i,j,l,a,v,m,order,opened,bad,ends,start,end,uncertain) {
    for (k in tlLabel) if (issue[k]==t) {
        i=++n
        while (i>1 && tlTime[order[i-1]]>tlTime[k]) { order[i]=order[i-1]; i-- }
        order[i]=k
    }
    for (i=1;i<=n;i++) {
        k=order[i]; v=tlValue[k]
        if (tlTies[t,v,tlTime[k]]>1) bad[v]=1
        if (tlKind[k]=="add") {
            if (opened[v]) bad[v]=1
            opened[v]=k
        } else {
            a=opened[v]
            if (!a) ends[k]=""
            else ends[a]=k
            delete opened[v]
        }
    }
    for (v in opened) ends[opened[v]]=""
    for (k in bad) {
        tlBroken[t]=1
        print "15 label",t,k,"ambiguous"
    }
    for (k in ends) {
        v=tlValue[k]; a=(tlKind[k]=="add" ? k : ""); l=(a ? ends[k] : k)
        m=(v=="blocked" ? "block" : "phase")
        if (bad[v]) continue
        uncertain=0
        # Two concurrent phase labels are not two independent elapsed times.
        if (m=="phase" && a && l) {
            for (j in ends) {
                if (j==k || bad[tlValue[j]] || tlValue[j]=="blocked") continue
                # A known boundary can rule out overlap, including adjacency.
                start=(tlKind[j]=="add" ? j : ""); end=(start ? ends[j] : j)
                if ((start && tlTime[start]>=tlTime[l]) || (end && tlTime[end]<=tlTime[a])) continue
                # A lone transition outside the span could enclose it.
                # Preserve its measured length but withhold the net value.
                if ((!end && tlTime[start]<tlTime[a]) || (!start && tlTime[end]>tlTime[l])) {
                    uncertain=1
                    continue
                }
                l=""
                print "15 label",t,ref[k],"overlap"
                break
            }
        }
        if (uncertain && l) print "15 label",t,ref[k],"possible-overlap"
        tlInterval(t,m,a,l,v,uncertain)
    }
}
function timelines(    t,k,f,s,n,j,parts,a) {
    for (k in data)
        if (issue[k] in tlTicket && kind[k]~/^(phase|wait|block|close)$/) invalid("mixed timeline and legacy intervals")
    for (t in tlTicket) {
        if (!(t in tickets) || tickets[t]=="missing") invalid("timeline without readable ticket")
        if (tlFull[t]) print "12 trail",t,"full manual"
        s=(tlProvider[t] ? tlProvider[t] : "unknown")
        n=split(s=="gl" ? "gl-state gl-label gl-note gl-mr" : s,parts," ")
        for (j=1;j<=n;j++) {
            s=parts[j]
            if (!tlComplete[t,s]) tlGap[t]=1
            if ((t,s) in tlStream) print "12",tlStream[t,s]
            else print "12 stream",t,s,"0 ? missing absent"
        }
    }
    for (k in tlCandidate) print "13",k
    for (k in tlPoint) {
        split(tlPoint[k],f); t=f[2]; s=f[3]; a=f[6]
        if ((t,s) in tlObserved && tlTime[k]>tlObserved[t,s]) invalid("event after observation")
        if (tlTime[k]>cutoff) { print "13 point",t,s,f[4],"after-cutoff"; continue }
        print "13",tlPoint[k]
        issue[k]=t; ref[k]=f[4]; tlKind[k]=a; tlValue[k]=f[7]; tlDate[k]=f[5]
        if (a=="close" || a=="reopen") tlState[k]=1
        if ((a=="add" || a=="drop") && f[7]!="verified") {
            tlLabel[k]=1
            tlTies[t,f[7],tlTime[k]]++
        }
    }
    prepareDeclarations()
    for (k in tlBasis) {
        split(tlBasis[k],f)
        j=f[2] SUBSEP tlSource(f[2],"state") SUBSEP f[3]
        if (tlKind[j]!="close") print "14 basis",f[2],f[3],"missing-or-excluded-close"
    }
    for (k in tlState) if (tlKind[k]=="close") tlClose(issue[k],k)
    tlPauseIndex()
    for (t in tlTicket) {
        tlPauses(t)
        tlLabels(t)
    }
}
