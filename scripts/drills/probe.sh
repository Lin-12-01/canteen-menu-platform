#!/bin/bash
# User-visible availability probe through the load balancer.
#   scripts/drills/probe.sh <seconds> <outfile> [path]
# Writes "epoch status latency" lines; prints failed requests and the longest outage.
source "$(dirname "$0")/../lib.sh"
DUR="${1:-120}"; OUT="${2:-$EVIDENCE/probe.txt}"; P="${3:-/readyz}"
URL="$(lb_url)$P"
end=$(( $(date +%s) + DUR )); : >"$OUT"
while [ "$(date +%s)" -lt "$end" ]; do
  r=$(curl -sk -o /dev/null -m 3 -w '%{http_code} %{time_total}' "$URL" || echo "000 3")
  echo "$(date +%s.%N | cut -c1-14) $r" >>"$OUT"
  sleep 0.5
done
python3 - "$OUT" <<'PY'
import sys
rows=[l.split() for l in open(sys.argv[1]) if l.strip()]
bad=[r for r in rows if r[1]!="200"]
gap=cur=0.0; start=None
for t,code,_ in rows:
    t=float(t)
    if code!="200":
        start = start if start is not None else t
        cur = t-start
        gap=max(gap,cur)
    else:
        start=None
print(f"probe: {len(rows)} requests, {len(bad)} failed ({100*len(bad)/max(len(rows),1):.2f}%), longest outage {gap:.1f}s")
PY
