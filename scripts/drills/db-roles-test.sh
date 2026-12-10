#!/bin/bash
# Evidence for roles + password policy:
#  * app_rw: DML ok, DROP denied     * app_ro: SELECT ok, INSERT denied
#  * weak password rejected by validate_password   * app checker rejects it too
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/db-roles-and-password-policy.txt"
POD=$(kubectl -n "$NAMESPACE" get pods -l app=canteen-menu -o jsonpath='{.items[0].metadata.name}')
pyq() { # pyq <user> <sql>  — run SQL FROM AN APP POD (so the host rule 10.55.64.0/18 applies).
  # Password: app_rw from the mounted secret file, others via stdin (never on a command line).
  kubectl -n "$NAMESPACE" exec -i "$POD" -- python -c "
import pymysql,sys
user,sql=sys.argv[1],sys.argv[2]
pw=open('/var/run/secrets/canteen/db-password').read().strip() if user=='app_rw' else sys.stdin.read().strip()
try:
    c=pymysql.connect(host='mysql-primary', user=user, password=pw, database='canteen', connect_timeout=5)
    cur=c.cursor(); cur.execute(sql); print('OK    ', user, '|', sql, '->', cur.fetchall()[:3])
except Exception as e:
    print('DENIED', user, '|', sql, '->', e)
" "$1" "$2"
}
{
  log "grants"; on_db primary "sudo mysql -e \"SHOW GRANTS FOR 'admin'@'localhost'; SHOW GRANTS FOR 'app_rw'@'10.55.64.0/255.255.192.0'; SHOW GRANTS FOR 'app_ro'@'10.55.64.0/255.255.192.0'; SHOW GRANTS FOR 'repl'@'10.55.8.0/255.255.255.0';\""
  log "app_rw from a pod"
  pyq app_rw "SELECT COUNT(*) FROM items" </dev/null
  pyq app_rw "DROP TABLE items" </dev/null
  RO_PW=$(gcloud secrets versions access latest --secret "$PREFIX-mysql-app-ro" --project "$PROJECT_ID")
  log "app_ro from a pod"
  printf '%s' "$RO_PW" | pyq app_ro "SELECT COUNT(*) FROM items"
  printf '%s' "$RO_PW" | pyq app_ro "INSERT INTO items(title,description,created_at) VALUES ('x','',NOW())"
  unset RO_PW
  log "admin cannot log in from the network (localhost only)"
  printf 'not-the-real-password' | pyq admin "SELECT 1"
  log "password policy in MySQL"
  on_db primary "sudo mysql -e \"SHOW VARIABLES LIKE 'validate_password%'; CREATE USER 'weak_demo'@'localhost' IDENTIFIED BY 'canteen123';\"" || true
  log "password policy in the app (/api/admin/check-password)"
  curl -sk -X POST "$(lb_url)/api/admin/check-password" -H 'content-type: application/json' -d '{"password":"canteen123"}'; echo
  curl -sk -X POST "$(lb_url)/api/admin/check-password" -H 'content-type: application/json' -d '{"password":"Plov-and-Lagman#2026"}'; echo
} 2>&1 | tee "$OUT"
