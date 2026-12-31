# Shared by offline reports and the opt-in host capture filter.
function token(x,p) { return length(x)==34 && substr(x,1,2)==p "-" && substr(x,3) ~ /^[0-9a-f]+$/ }
function supported(v,a) {
    if (a ~ /^(guard|issue\.(comment|priority|status))$/) return 1
    return v=="v2" && (a ~ /^issue\.(close|summary|get\.strict|claim\.(claim|get|release)|retry\.(get|incr|reset))$/ ||
                       a ~ /^integration\.(push|pr-list|pr-create|pr-view)$/)
}
# A new or misspelled action is not evidence of a known exclusion.
function knownAction(a) {
    return supported("v2",a) || a ~ /^(doctor|platform|labels\.init|workspace\.(status|start|finish))$/ ||
           a ~ /^issue\.(get|list|create|label|evidence|timeline|reopen)$/ ||
           a ~ /^integration\.(local|release-view|release-create)$/ ||
           a ~ /^smoke\.(read|sandbox|require-origin)$/
}
function verifiedValue(x) { return x~/^(confirmed|mismatch|unknown)$/ }
function claimWrite(a) { return a=="issue.claim.claim" || a=="issue.claim.release" }
function primaryWrite(a) {
    return claimWrite(a) || a~/^(issue\.(close|comment)|integration\.(push|pr-create))$/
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
    if (n==25 && (!primaryWrite(ev["action"]) || !verifiedValue(ev["audit_verification"]) ||
        ev["claim_ref_state"]!~/^(available|withheld|matched|unknown)$/)) return 0
    return ev["schema"]=="iloop.runtime." v && ev["result"]~/^(success|failed|partial|denied)$/ &&
           ev["role"]~/^(planner|developer|reviewer|unknown)$/ && token(ev["event_id"],"e") &&
           (ev["run_id"]=="unknown" || token(ev["run_id"],"r"))
}
