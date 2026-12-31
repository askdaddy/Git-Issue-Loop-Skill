# fd 3 can be inherited by a provider. Project, never archive the raw stream.
# Without capture_slot, revalidate the local files before exporting a snapshot.
function positive(x) { return x ~ /^[1-9][0-9]*$/ }
function role(x) { return x ~ /^(planner|developer|reviewer|unknown)$/ }
function run(x) { return x == "unknown" || token(x,"r") }
function utc(x,    mask) {
    mask=x
    gsub(/[0-9]/,"0",mask)
    return mask=="0000-00-00T00:00:00Z"
}
function reject() { bad=1; exit 2 }
function receipt(    v) {
    if (!positive(capture_slot) || !decode($0)) reject()
    v=substr(ev["schema"],length("iloop.runtime.")+1)
    if ((!positive(ev["issue"]) && ev["issue"]!="unknown") ||
        !supported(v,ev["action"]) || !utc(ev["time"])) reject()
    prev=(v=="v1" ? "unknown" : ev["previous_run_id"])
    if (!run(prev)) reject()
    return "receipt " capture_slot " " v " " ev["issue"] " " ev["action"] " " ev["role"] " " ev["run_id"] " " prev " " ev["event_id"] " " ev["time"]
}
function valid() {
    if ($1=="host") return NF==6 && $2=="v1" && token($3,"s") && token($4,"t") && positive($5) && (positive($6) || $6=="0")
    if (!positive($2)) return 0
    if ($1=="dispatch") return NF==11 && utc($3) && $4~/^(standard|direct|inherited)$/ &&
        $5~/^v[12]$/ && positive($6) && ($7=="unknown" || knownAction($7)) && role($8) &&
        $9~/^(on|off)$/ && run($10) && run($11)
    if ($1=="started") return NF==5 && token($3,"s") && token($4,"t") && positive($5)
    if ($1=="finish") return NF==4 && $3~/^(completed|interrupted)$/ && $4~/^(reliable|failed|off)$/
    if ($1=="duplicate") return NF==4 && $3=="v1" && positive($4) && length($4)<=15
    if ($1=="receipt") return NF==10 && $3~/^v[12]$/ && (positive($4) || $4=="unknown") &&
        supported($3,$5) && role($6) && run($7) && run($8) && token($9,"e") && utc($10)
    return 0
}
{ sub(/\r$/,"") }
capture_slot!="" {
    if (NR==1) { raw=$0; projected=receipt() }
    else if (raw!=$0) reject()
    next
}
{
    if (!valid()) reject()
    $1=$1
    print
}
END {
    if (bad) exit 2
    if (projected!="") {
        print projected
        eventOutcome()
        if (NR>1) print "duplicate",capture_slot,"v1",NR-1
    }
}
