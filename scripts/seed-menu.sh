#!/bin/bash
# Put today's canteen menu into the app through the load balancer.
#   scripts/seed-menu.sh [https://LB_IP]
source "$(dirname "$0")/lib.sh"
URL="${1:-$(lb_url)}"
post() { curl -sk -X POST "$URL/api/items" -H 'content-type: application/json' -d "$1"; echo; }
post '{"title":"Plov","description":"Beef plov with carrots and chickpeas, 350 g — 1600 KZT"}'
post '{"title":"Lagman","description":"Hand-pulled noodles, beef, vegetables, 400 g — 1800 KZT"}'
post '{"title":"Manti (5 pcs)","description":"Steamed dumplings with beef and onion, sour cream — 1500 KZT"}'
post '{"title":"Borscht","description":"Beetroot soup with sour cream, 300 ml — 900 KZT"}'
post '{"title":"Olivier salad","description":"150 g — 700 KZT"}'
post '{"title":"Baursaks (6 pcs)","description":"Fried dough, served with tea — 400 KZT"}'
post '{"title":"Kompot","description":"Dried-fruit drink, 250 ml — 300 KZT"}'
post '{"title":"Black tea with milk","description":"Kazakh style, 300 ml — 250 KZT"}'
curl -sk "$URL/api/items?limit=100" | python3 -m json.tool | head -40
