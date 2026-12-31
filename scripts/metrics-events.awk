# Independent call records, keyed by the capture slot assigned BEFORE execution.
# An event ID deduplicates receipts; it never identifies an expected invocation.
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
    receipt[id]=eid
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
        timingSlot(id,issue[slot[id]],reason ? "" : receipt[id])
        if (!reason && receipt[id]) print "31 command",id,(id in ticks ? ticks[id] "s" : "unknown")
        print "30 call",issue[slot[id]],id,version[id],action[id],
              (reason ? "unknown:" reason : receipt[id] ? "matched" : "uncovered")
    }
    timingTotals()
    print "02 rate coverage call","total=" expected+skipped,"expected=" (reliable && !unclear ? expected+0 : "unknown"),"excluded=" skipped+0,
          "invalid=" malformed+0,"conflicts=" conflict+0,"orphan=" orphan+0,"after-cutoff=" late+0,
          (reason ? "unknown:" reason : "matched=" matchCount+0 " uncovered=" expected-matchCount " " matchCount+0 "/" expected)
    if (reason) print "03 duration command precision=1000ms unknown:" reason
    else print "03 duration command precision=1000ms unit=s","total=" expected+0,"excluded=" skipped+0,"valid=" measured+0,
               "unknown=" expected-measured,"zero-ticks=" coarseZero+0,
               "sum=" (measured ? commandSeconds+0 : "unknown")
}
