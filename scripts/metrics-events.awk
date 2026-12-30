# Independent call records, keyed by the capture slot assigned BEFORE execution.
# An event ID deduplicates receipts; it never identifies an expected invocation.
function supported(v,a) {
    if (a ~ /^(guard|issue\.(comment|priority|status))$/) return 1
    return v=="v2" && (a ~ /^issue\.(close|summary|claim\.(claim|get|release)|retry\.(get|incr|reset))$/ ||
                       a ~ /^integration\.(push|pr-list|pr-create|pr-view)$/)
}
function registerCall(k,    id,why) {
    id=ref[k]
    if (NF!=8 || $6!~/^v[12]$/ || $7!~/^[a-z][a-z.-]*$/ || $8!~/^(on|off|nested)$/ ||
        id in slot) invalid("call ledger entry")
    slot[id]=k; version[id]=$6; action[id]=$7
    if ($8!="on") why=$8
    else if (!supported($6,$7)) why="unsupported"
    else if (at[k]<0) { unclear++; why="unknown-start" }
    else if (!inside(at[k])) why="outside"
    if (why) {
        print "30 call",issue[k],id,$6,"excluded",why
        skipped++
    } else {
        eligible[id]=1
        expected++
    }
}
# Accept only the emitter's flat, fixed-order NDJSON. Reordered JSON, extra
# fields or ill-typed terminal records cannot provide evidence of coverage.
function decode(raw,    cols,n,i,fields,label,z,keys,v) {
    if (raw!~/^\{.*\}$/) return 0
    n=split(substr(raw,2,length(raw)-2),cols,",")
    if (n!=15 && n!=21 && n!=25) return 0
    v=(n==15 ? "v1" : "v2")
    keys="schema run_id event_id time skill_tag skill_sha issue role action result rule exit_code duration_ms checkpoint side_effects previous_run_id target verification observed pr node"
    if (n==25) keys=keys " write_exit_code audit_exit_code audit_verification claim_ref_state"
    split(keys,fields," ")
    for (i=1;i<=n;i++) {
        label="\"" fields[i] "\":"
        if (index(cols[i],label)!=1) return 0
        z=substr(cols[i],length(label)+1)
        if (i==12 || i==13 || i==22 || i==23) {
            if (z!="\"unknown\"" && z!~/^(0|[1-9][0-9]*)$/) return 0
            if (i>=22 && z+0>255) return 0
        } else if (z!~/^"[A-Za-z0-9._:-]+"$/) return 0
        gsub(/"/,"",z)
        ev[fields[i]]=z
    }
    if (n==25 && (ev["action"]!~/^(issue\.(close|comment|claim\.(claim|release))|integration\.(push|pr-create))$/ ||
        ev["audit_verification"]!~/^(confirmed|mismatch|unknown)$/ ||
        ev["claim_ref_state"]!~/^(available|withheld|matched|unknown)$/)) return 0
    return ev["schema"]=="iloop.runtime." v && ev["result"]~/^(success|failed|partial|denied)$/ &&
           ev["role"]~/^(planner|developer|reviewer|unknown)$/ && token(ev["event_id"],"e") &&
           (ev["run_id"]=="unknown" || token(ev["run_id"],"r"))
}
function observe(id,raw,    eid,t,k,ms) {
    if (!decode(raw)) { malformed++; return }
    eid=ev["event_id"]
    t=(ev["time"]=="unknown" ? -1 : stamp(ev["time"]))
    if (t>cutoff) { late++; return }
    if (eid in owner) {
        # Identical repeats in a slot have already collapsed in the input set.
        conflict++
        return
    }
    owner[eid]=id
    if (!(id in slot)) { orphan++; return }
    k=slot[id]
    if (ev["schema"]!="iloop.runtime." version[id] || ev["issue"]!=issue[k] ||
        ev["action"]!=action[id] || t<at[k] || t<0 || id in receipt) {
        conflict++
        return
    }
    receipt[id]=1
    if (!(id in eligible)) return
    ms=ev["duration_ms"]
    if (ms=="unknown") return
    if (ms%1000) { malformed++; return }
    if (ms==0) coarseZero++
    ticks[id]=ms/1000
    measured++
    commandSeconds+=ms/1000
}
function coverage(    k,id,item,reason,matchCount) {
    for (k in active) if (kind[k]=="call") { $0=data[k]; registerCall(k) }
    for (k in payload) {
        split(k,item,SUBSEP)
        observe(item[1],item[2])
    }
    if (!reliable) reason="no-reliable-ledger"
    else if (unclear) reason="unknown-start"
    else if (!expected) reason="no-eligible-calls"
    else if (!captured) reason="capture-unavailable"
    else if (malformed || conflict || orphan) reason="ambiguous-events"
    for (id in eligible) {
        if (receipt[id]) matchCount++
        if (!reason && receipt[id]) print "31 command",id,(id in ticks ? ticks[id] "s" : "unknown")
        print "30 call",issue[slot[id]],id,version[id],action[id],
              (reason ? "unknown:" reason : receipt[id] ? "matched" : "uncovered")
    }
    print "02 rate coverage call","total=" expected+skipped,"expected=" (reliable && !unclear ? expected+0 : "unknown"),"excluded=" skipped+0,
          "invalid=" malformed+0,"conflicts=" conflict+0,"orphan=" orphan+0,"after-cutoff=" late+0,
          (reason ? "unknown:" reason : "matched=" matchCount+0 " uncovered=" expected-matchCount " " matchCount+0 "/" expected)
    if (reason) print "03 duration command precision=1000ms unknown:" reason
    else print "03 duration command precision=1000ms unit=s","total=" expected+0,"excluded=" skipped+0,"valid=" measured+0,
               "unknown=" expected-measured,"zero-ticks=" coarseZero+0,
               "sum=" (measured ? commandSeconds+0 : "unknown")
}
