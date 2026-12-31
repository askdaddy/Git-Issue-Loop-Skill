# A rate always has its own unit, eligible population and undecidable cases.
function classify(metric,unit,id,status,reason) {
    outcomes[metric,status]++
    print "20 decision", metric, unit, id, status, reason
}
function rate(metric,unit,    yes,n,u,x) {
    yes=outcomes[metric,"yes"]+0
    n=yes+outcomes[metric,"no"]; u=outcomes[metric,"unknown"]+0; x=outcomes[metric,"excluded"]+0
    print "02 rate",metric,unit,"total=" n+u+x,"valid=" n,"unknown=" u,"excluded=" x,
          "yes=" yes,"no=" n-yes,(n ? yes "/" n : "unknown:no-decidable-sample")
}
function review(k,t,    r,when) {
    if (NF!=8 || !number($6) || $7!~/^(pass|fail|unknown)$/) invalid("review")
    r=$6+0
    when=($8=="none" ? -2 : stamp($8))
    if ($7!="fail" && when>=0) invalid("rework without confirmed failure")
    if ((t,r) in roundKey) ambiguous[t]=1
    roundKey[t,r]=k
    print "24 review",t,ref[k],"round=" r,$7,"rework=" (when>cutoff ? "?" : $8)
    verdict[k]=$7; redo[k]=when
    rounds[t]++
    if (at[k]<0) ambiguous[t]=1
}
function quality(t,    i,k,first,prev,n,bad,status,reason,last) {
    # Round numbers are evidence of position, independent of input order.
    prev=-1
    for (i=1;i<=rounds[t];i++) {
        if (!((t,i) in roundKey)) { ambiguous[t]=1; continue }
        k=roundKey[t,i]
        if (at[k]<prev) ambiguous[t]=1
        prev=at[k]
        if (redo[k]>=0 && redo[k]<at[k]) bad=1
        if (redo[k]>=at[k] && redo[k]>=0 && redo[k]<=cutoff) n++
        else if (redo[k]!=-2 || verdict[k]=="unknown") bad=1
    }
    first=roundKey[t,1]
    if ((tickets[t]!="complete" && !structuredQA[t]) || ambiguous[t]) {
        status="unknown"; reason="incomplete-or-conflicting-history"
    } else if (!first || !inside(at[first])) {
        status="excluded"; reason=(first ? "first-outside" : "no-review")
    } else if (verdict[first]=="unknown") {
        status="unknown"; reason="unverified-first"
    } else {
        status=(verdict[first]=="pass" ? "yes" : "no"); reason="first-" verdict[first]
    }
    classify("first-pass","ticket",t,status,reason)
    if (hasDeclarations) {
        last=roundKey[t,rounds[t]]
        if (!ambiguous[t] && first && inside(at[first]) && (tickets[t]=="complete" || structuredQA[t])) {
            classify("final-pass","ticket",t,(verdict[last]=="pass" ? "yes" : verdict[last]=="fail" ? "no" : "unknown"),
                     "final-" verdict[last])
        } else classify("final-pass","ticket",t,status,reason)
    }
    if (status=="yes" || status=="no") {
        status=(n ? "yes" : bad ? "unknown" : "no")
        reason=(n ? "confirmed-rounds=" n : bad ? "unresolved-rework" : "no-rework")
        reworks+=n
    }
    classify("rework","ticket",t,status,reason)
}
function rule(k,t,    metric,proof,state,reason) {
    metric=kind[k]
    if (NF!=6) invalid("protocol opportunity")
    if (metric=="enter" && ++entered[t]>1) invalid("ambiguous first entry")
    proof=$6
    if (proof!="?" && proof!="breach" && proof!="na") proof=stamp(proof)
    if (at[k]<0) { state="unknown"; reason="no-time" }
    else if (!inside(at[k]) || proof=="na") { state="excluded"; reason=(proof=="na" ? "not-applicable" : "outside") }
    else if (proof=="?" || proof==at[k] || (proof!="breach" && proof>cutoff)) {
        state="unknown"; reason="unproven-order"
    } else if (proof=="breach" || proof>at[k]) { state="no"; reason="confirmed-deviation" }
    else { state="yes"; reason="prior-evidence" }
    classify(metric,"opportunity",t "/" ref[k],state,reason)
}

# Clip only closed intervals. Gaps cannot be closed by the window boundary.
function interval(k,metric,a,b,    status) {
    if (a>=hi || (b>=0 && b<=lo && (a<0 || a<=b))) {
        omitted[metric]++; status="outside"
    } else if (a<0 || b<0 || b>cutoff || a>=b) {
        gaps[metric]++; status="unknown-endpoints"
    } else {
        left[k]=later(a,lo); right[k]=earlier(b,hi)
        return 1
    }
    print "21 interval",metric,issue[k],ref[k],status
    return 0
}
function elapsed(metric,x) { valid[metric]++; seconds[metric]+=x }
function duration(metric,    n,g,x) {
    n=valid[metric]+0; g=gaps[metric]+0; x=omitted[metric]+0
    print "03 duration",metric,"unit=s precision=1s","total=" n+g+x,"valid=" n,"unknown=" g,"excluded=" x,
          "sum=" (n ? seconds[metric] : "unknown"),"mean=" (n ? sprintf("%.3f",seconds[metric]/n) : "unknown")
}
function occupancy(k,t,    id) {
    if (NF!=6 || ($6!="?" && !token($6,"c"))) invalid("claim id")
    if ($6=="?") {
        gaps["occupancy"]++
        print "21 interval occupancy",t,ref[k],"unknown-link"
        return
    }
    id=t SUBSEP $6
    if ((id,kind[k]) in endpoint) collision[id]=1
    endpoint[id,kind[k]]=k
    pairs[id]=1
}
function pair(id,    a,b,x) {
    a=endpoint[id,"claim"]; b=endpoint[id,"release"]
    if (collision[id] || !a || !b) {
        gaps["occupancy"]++
        print "21 interval occupancy",issue[a ? a : b],"unknown-pair"
    } else if (interval(a,"occupancy",at[a],at[b])) {
        x=right[a]-left[a]
        elapsed("occupancy",x)
        print "21 interval occupancy",issue[a],ref[a],ref[b],left[a],right[a],x
    }
}
function pauseSegment(k,t,    end,broken) {
    if ((kind[k]=="block" && NF!=6) || (kind[k]=="wait" && NF!=9)) invalid("pause")
    end=stamp($6)
    if (kind[k]=="wait" && !($7=="-" && $8=="-" && $9=="-")) {
        broken=(!token($7,"r") || !token($8,"r") || $7==$8 || $7!=$9)
    }
    if (broken) end=-1
    if (interval(k,kind[k],at[k],end)) {
        print "21 interval",kind[k],t,ref[k],left[k],right[k]
        delta[t,left[k],kind[k]]++
        delta[t,right[k],kind[k]]--
        times[t,left[k]]=times[t,right[k]]=1
    } else if (at[k]<hi && (end<0 || end>lo || end<at[k])) {
        gapAt[t]=((t in gapAt) ? earlier(gapAt[t],at[k]) : at[k])
    }
}
# Sweep this ticket's distinct boundaries once. A blocked second takes
# precedence over waiting, regardless of duplicates or nested records.
function merge(t,    j,a,i,p,q,k,x,y,mode,prev,n,pts) {
    for (j in times) {
        split(j,a,SUBSEP)
        if (a[1]!=t) continue
        p=a[2]+0
        i=++n
        while (i>1 && pts[i-1]>p) { pts[i]=pts[i-1]; i-- }
        pts[i]=p
    }
    for (i=1;i<=n;i++) {
        p=pts[i]; x+=delta[t,p,"block"]; y+=delta[t,p,"wait"]
        mode=(x ? "block" : y ? "wait" : "")
        if (mode==prev) continue
        if (prev) {
            k=++segments[t]
            segStart[t,k]=q; segEnd[t,k]=p
            elapsed(prev,p-q)
            print "22 union",t,prev,q,p,p-q
        }
        q=p; prev=mode
    }
}
function phase(k,t,    name,net,b,a,i,cut,span) {
    if (NF!=8 || $7!~/^(research|innovation|plan|execute|review)$/ || $8!~/^(full|partial)$/) invalid("phase")
    name=$7; net=name "-net"
    if (!interval(k,name,at[k],stamp($6))) {
        if (at[k]>=hi || (stamp($6)>=0 && stamp($6)<=lo && at[k]<=stamp($6))) omitted[net]++
        else gaps[net]++
        return
    }
    a=left[k]; b=right[k]; span=b-a
    elapsed(name,span)
    if ($8!="full" || (t in gapAt && gapAt[t]<b)) {
        gaps[net]++
        print "23 stage",t,ref[k],name,a,b,span,"net=unknown:incomplete-timeline"
        return
    }
    for (i=1;i<=segments[t];i++)
        cut+=later(0,earlier(b,segEnd[t,i])-later(a,segStart[t,i]))
    elapsed(net,span-cut)
    print "23 stage",t,ref[k],name,a,b,span,"net=" span-cut
}
function facts(    k,t,id,i,n,names) {
    for (k in active) {
        $0=data[k]; t=issue[k]
        if ($1=="review") review(k,t)
        if ($1=="claim" || $1=="release") occupancy(k,t)
        if ($1=="enter" || $1=="close") rule(k,t)
        if ($1=="wait" || $1=="block") pauseSegment(k,t)
    }
    for (t in tickets) { quality(t); merge(t) }
    for (id in pairs) pair(id)
    for (k in active) if (kind[k]=="phase") { $0=data[k]; phase(k,issue[k]) }
    rate("first-pass","ticket"); rate("rework","ticket")
    if (hasDeclarations) rate("final-pass","ticket")
    print "04 confirmed-rework-rounds", reworks+0
    rate("enter","opportunity"); rate("close","opportunity")
    n=split("research innovation plan execute review",names)
    for (i=1;i<=n;i++) { duration(names[i]); duration(names[i] "-net") }
    duration("wait"); duration("block"); duration("occupancy")
}
