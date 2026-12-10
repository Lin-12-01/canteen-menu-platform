#!/bin/bash
# Upload a dish photo, get a 60-second signed URL, download it, wait, show it expired.
source "$(dirname "$0")/../lib.sh"
OUT="$EVIDENCE/signed-url.txt"; URL=$(lb_url)
{
  ID=$(curl -sk -X POST "$URL/api/items" -H 'content-type: application/json' -d '{"title":"Samsa","description":"Baked pastry with lamb — 600 KZT"}' | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
  printf 'fake-jpeg-bytes-for-demo' >/tmp/samsa.jpg
  curl -sk -X POST "$URL/api/items/$ID/attachment" -F "file=@/tmp/samsa.jpg;type=image/jpeg"; echo
  S=$(curl -sk "$URL/api/items/$ID/attachment-url?ttl=60" | python3 -c 'import sys,json;print(json.load(sys.stdin)["url"])')
  echo "signed URL (truncated): ${S:0:140}..."
  log "download now:"; curl -s -o /dev/null -w 'HTTP %{http_code}\n' "$S"
  log "direct, unsigned object URL (bucket is private):"
  curl -s -o /dev/null -w 'HTTP %{http_code}\n' "https://storage.googleapis.com/$BUCKET/$(echo "$S" | sed -E 's#https://storage.googleapis.com/[^/]+/([^?]+).*#\1#')"
  log "waiting 70 s for expiry..."; sleep 70
  curl -s -w '\nHTTP %{http_code}\n' "$S" | tail -3
} 2>&1 | tee "$OUT"
