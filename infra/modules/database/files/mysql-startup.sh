#!/bin/bash
# =============================================================================
# MySQL node bootstrap — runs as root on EVERY boot (GCE startup-script).
# Idempotent: first boot installs/initialises, later boots only re-apply config.
#
# Role and settings come from instance metadata (non-secret). Passwords are read
# from Secret Manager with the VM's own service account and written to
# /etc/mysql/canteen/*.pw (root:root 0400). Nothing secret is logged:
# no `set -x`, SQL goes to mysql via stdin, not via argv.
# =============================================================================
set -euo pipefail
exec > >(logger -t mysql-startup) 2>&1
umask 077

MD=http://metadata.google.internal/computeMetadata/v1
md() { curl -sf -H 'Metadata-Flavor: Google' "$MD/$1"; }
attr() { md "instance/attributes/$1"; }

ROLE=$(attr mysql-role)                 # primary | replica
SERVER_ID=$(attr mysql-server-id)
PRIMARY_IP=$(attr mysql-primary-ip)
APP_CIDR=$(attr mysql-app-cidr)         # Pod range, e.g. 10.55.64.0/18
DB_CIDR=$(attr mysql-db-cidr)           # e.g. 10.55.8.0/24
DB_NAME=$(attr mysql-database)
SECRET_PREFIX=$(attr mysql-secret-prefix)
BACKUP_BUCKET=$(attr mysql-backup-bucket)
BACKUP_EVERY_H=$(attr mysql-backup-every-h)
PW_MIN=$(attr mysql-pw-min-length)
PW_SYM=$(attr mysql-pw-require-sym)
PROJECT=$(md project/project-id)
MY_IP=$(md instance/network-interfaces/0/ip)
STATE=/var/lib/canteen
mkdir -p "$STATE"
echo "role=$ROLE server_id=$SERVER_ID ip=$MY_IP"

# CIDR -> "network/netmask" form for MySQL account host names
cidr_to_mask() {
  python3 -c 'import ipaddress,sys; n=ipaddress.ip_network(sys.argv[1]); print(f"{n.network_address}/{n.netmask}")' "$1"
}
APP_HOST=$(cidr_to_mask "$APP_CIDR")
DB_HOST=$(cidr_to_mask "$DB_CIDR")

token() {
  md instance/service-accounts/default/token |
    python3 -c 'import sys,json; print(json.load(sys.stdin)["access_token"])'
}
secret_once() { # latest version of a Secret Manager secret
  curl -sf -H "Authorization: Bearer $(token)" \
    "https://secretmanager.googleapis.com/v1/projects/$PROJECT/secrets/$1/versions/latest:access" |
    python3 -c 'import sys,json,base64; print(base64.b64decode(json.load(sys.stdin)["payload"]["data"]).decode(), end="")'
}
secret() { # IAM bindings can take a minute to propagate after terraform apply -> retry
  local i
  for i in $(seq 1 30); do
    if secret_once "$1"; then return 0; fi
    echo "secret $1 not readable yet (try $i), retrying in 10s" >&2
    sleep 10
  done
  return 1
}

# ---------------------------------------------------------------- data disk ---
DEV=/dev/disk/by-id/google-mysql-data
for _ in $(seq 1 60); do [ -e "$DEV" ] && break; sleep 2; done
if ! blkid "$DEV" >/dev/null 2>&1; then
  echo "formatting empty data disk"
  mkfs.ext4 -q -m 0 -L mysqldata -E lazy_itable_init=0,lazy_journal_init=0,discard "$DEV"
fi
mkdir -p /mnt/disks/mysql /var/lib/mysql
grep -q 'LABEL=mysqldata' /etc/fstab ||
  echo 'LABEL=mysqldata /mnt/disks/mysql ext4 discard,defaults,nofail 0 2' >>/etc/fstab
mountpoint -q /mnt/disks/mysql || mount /mnt/disks/mysql
mkdir -p /mnt/disks/mysql/data
# bind-mount a sub-directory (the disk root has lost+found, which breaks --initialize)
grep -q '/mnt/disks/mysql/data' /etc/fstab ||
  echo '/mnt/disks/mysql/data /var/lib/mysql none bind,x-systemd.requires-mounts-for=/mnt/disks/mysql 0 0' >>/etc/fstab
mountpoint -q /var/lib/mysql || mount /var/lib/mysql

# ----------------------------------------------------------- packages (once) ---
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
if ! command -v mysqld >/dev/null 2>&1; then
  APT_OPTS=(-y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  for i in $(seq 1 20); do apt-get update -q && break; echo "apt update failed (NAT not ready?), retry $i"; sleep 15; done
  apt-get "${APT_OPTS[@]}" upgrade
  apt-get "${APT_OPTS[@]}" install mysql-server unattended-upgrades
  # patching: security updates install automatically every day
  printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
    >/etc/apt/apt.conf.d/20auto-upgrades
fi
if [ ! -x /usr/bin/google_cloud_ops_agent_engine ] && [ ! -d /opt/google-cloud-ops-agent ]; then
  curl -sSfo /tmp/add-ops-agent.sh https://dl.google.com/cloudagents/add-google-cloud-ops-agent-repo.sh
  bash /tmp/add-ops-agent.sh --also-install || echo "WARN: ops agent install failed (will retry next boot)"
fi

# ------------------------------------------------------------------ secrets ---
SECRETS=/etc/mysql/canteen
install -d -m 0700 -o root -g root "$SECRETS"
for u in admin app-rw app-ro repl; do
  secret "$SECRET_PREFIX-$u" >"$SECRETS/$u.pw.new"
  mv "$SECRETS/$u.pw.new" "$SECRETS/$u.pw"
  chmod 0400 "$SECRETS/$u.pw"
done
ADMIN_PW=$(cat "$SECRETS/admin.pw")
RW_PW=$(cat "$SECRETS/app-rw.pw")
RO_PW=$(cat "$SECRETS/app-ro.pw")
REPL_PW=$(cat "$SECRETS/repl.pw")

mysql_root() { mysql --protocol=socket -uroot "$@"; } # root = auth_socket, no password

# validate_password component: install once, without writing to the binlog
# (so the replica never receives a duplicate INSTALL COMPONENT).
systemctl start mysql
if [ "$(mysql_root -NBe "SELECT COUNT(*) FROM mysql.component WHERE component_urn='file://component_validate_password'")" = "0" ]; then
  mysql_root <<SQL
SET SESSION sql_log_bin = 0;
INSTALL COMPONENT 'file://component_validate_password';
SQL
fi
SPECIAL=0; [ "$PW_SYM" = "1" ] && SPECIAL=1
mysql_root <<SQL
SET PERSIST validate_password.length = $PW_MIN;
SET PERSIST validate_password.policy = 'MEDIUM';
SET PERSIST validate_password.mixed_case_count = 1;
SET PERSIST validate_password.number_count = 1;
SET PERSIST validate_password.special_char_count = $SPECIAL;
SET PERSIST validate_password.check_user_name = ON;
SQL

# ------------------------------------------------------------------- config ---
READ_ONLY=""
if [ "$ROLE" = "replica" ] && [ ! -f "$STATE/promoted" ]; then
  READ_ONLY=$'read_only = ON\nsuper_read_only = ON'
fi
cat >/etc/mysql/mysql.conf.d/zz-canteen.cnf <<CNF
# managed by mysql-startup.sh — do not edit by hand
[mysqld]
bind-address              = $MY_IP
mysqlx                    = OFF
server-id                 = $SERVER_ID
log_bin                   = mysql-bin
binlog_format             = ROW
gtid_mode                 = ON
enforce_gtid_consistency  = ON
binlog_expire_logs_seconds = 604800
relay_log                 = relay-bin
skip_name_resolve         = ON
local_infile              = OFF
max_connections           = 200
innodb_buffer_pool_size   = 256M
slow_query_log            = ON
long_query_time           = 1
$READ_ONLY
CNF
chmod 0644 /etc/mysql/mysql.conf.d/zz-canteen.cnf
systemctl enable mysql
systemctl restart mysql

# ------------------------------------------------------- users and schema -----
if [ "$ROLE" = "primary" ] || [ -f "$STATE/promoted" ]; then
  # Runs with binlog ON so the replica receives the same users/schema.
  mysql_root <<SQL
CREATE DATABASE IF NOT EXISTS \`$DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;

-- The table is owned/created by the DBA, so the app account needs NO DDL rights.
CREATE TABLE IF NOT EXISTS \`$DB_NAME\`.items (
  id              INT          NOT NULL AUTO_INCREMENT PRIMARY KEY,
  title           VARCHAR(200) NOT NULL,
  description     TEXT         NOT NULL,
  created_at      DATETIME     NOT NULL,
  attachment_key  VARCHAR(300) NULL,
  attachment_name VARCHAR(200) NULL,
  attachment_type VARCHAR(100) NULL
) ENGINE=InnoDB;

-- admin: schema owner for humans on the DB host, never used by the app
CREATE USER IF NOT EXISTS 'admin'@'localhost' IDENTIFIED BY '$ADMIN_PW';
ALTER USER 'admin'@'localhost' IDENTIFIED BY '$ADMIN_PW';
GRANT ALL PRIVILEGES ON \`$DB_NAME\`.* TO 'admin'@'localhost';

-- app_rw: DML only, only from the Pod range
CREATE USER IF NOT EXISTS 'app_rw'@'$APP_HOST' IDENTIFIED BY '$RW_PW' WITH MAX_USER_CONNECTIONS 140; -- 8 pods x SQLAlchemy pool 15 + margin
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$DB_NAME\`.* TO 'app_rw'@'$APP_HOST';

-- app_ro: read-only (reports, analytics)
CREATE USER IF NOT EXISTS 'app_ro'@'$APP_HOST' IDENTIFIED BY '$RO_PW' WITH MAX_USER_CONNECTIONS 10;
ALTER USER 'app_ro'@'$APP_HOST' IDENTIFIED BY '$RO_PW';
GRANT SELECT ON \`$DB_NAME\`.* TO 'app_ro'@'$APP_HOST';

-- repl: binlog streaming, only from the DB subnet
CREATE USER IF NOT EXISTS 'repl'@'$DB_HOST' IDENTIFIED BY '$REPL_PW' REQUIRE SSL;
ALTER USER 'repl'@'$DB_HOST' IDENTIFIED BY '$REPL_PW' REQUIRE SSL;
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'$DB_HOST';

-- backup: OS user "backup" via auth_socket (no password at all), read-only
CREATE USER IF NOT EXISTS 'backup'@'localhost' IDENTIFIED WITH auth_socket;
GRANT SELECT, SHOW VIEW, TRIGGER, LOCK TABLES, EVENT ON \`$DB_NAME\`.* TO 'backup'@'localhost';
SQL
  # app_rw is NOT reset on every boot: rotation uses dual passwords
  # (scripts/rotate-app-rw.sh: RETAIN CURRENT PASSWORD -> redeploy -> DISCARD OLD).
fi

if [ "$ROLE" = "replica" ] && [ ! -f "$STATE/promoted" ]; then
  if [ -z "$(mysql_root -NBe 'SHOW REPLICA STATUS')" ]; then
    echo "configuring replication from $PRIMARY_IP"
    mysql_root <<SQL
CHANGE REPLICATION SOURCE TO
  SOURCE_HOST = '$PRIMARY_IP',
  SOURCE_PORT = 3306,
  SOURCE_USER = 'repl',
  SOURCE_PASSWORD = '$REPL_PW',
  SOURCE_AUTO_POSITION = 1,
  SOURCE_SSL = 1,
  SOURCE_CONNECT_RETRY = 10,
  SOURCE_RETRY_COUNT = 8640;
START REPLICA;
SQL
  else
    mysql_root -e 'START REPLICA' || true
  fi
fi

# ----------------------------------------------------- logical backups --------
install -d -m 0750 -o backup -g backup /var/backups/mysql
cat >/usr/local/bin/mysql-backup.sh <<'BACKUP'
#!/bin/bash
# mysqldump -> gzip -> gs://<bucket>/mysql/<host>/  (runs as OS user "backup")
set -euo pipefail
MD=http://metadata.google.internal/computeMetadata/v1
md() { curl -sf -H 'Metadata-Flavor: Google' "$MD/$1"; }
BUCKET=$(md instance/attributes/mysql-backup-bucket)
DB=$(md instance/attributes/mysql-database)
HOST=$(hostname -s)
TS=$(date -u +%Y%m%dT%H%M%SZ)
FILE=/var/backups/mysql/$DB-$TS.sql.gz
mysqldump --single-transaction --no-tablespaces --set-gtid-purged=OFF --triggers "$DB" | gzip -9 >"$FILE"
TOKEN=$(md instance/service-accounts/default/token | python3 -c 'import sys,json; print(json.load(sys.stdin)["access_token"])')
curl -sSf -X POST -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/gzip' \
  --data-binary @"$FILE" \
  "https://storage.googleapis.com/upload/storage/v1/b/$BUCKET/o?uploadType=media&name=mysql/$HOST/$DB-$TS.sql.gz" >/dev/null
find /var/backups/mysql -name '*.sql.gz' -mtime +2 -delete
echo "backup ok: gs://$BUCKET/mysql/$HOST/$DB-$TS.sql.gz ($(stat -c %s "$FILE") bytes)"
BACKUP
chmod 0755 /usr/local/bin/mysql-backup.sh

cat >/etc/systemd/system/mysql-backup.service <<UNIT
[Unit]
Description=Logical MySQL backup to GCS (RPO ${BACKUP_EVERY_H}h)
After=mysql.service
[Service]
Type=oneshot
User=backup
Group=backup
ExecStart=/usr/local/bin/mysql-backup.sh
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=/var/backups/mysql
UNIT
cat >/etc/systemd/system/mysql-backup.timer <<UNIT
[Unit]
Description=Run mysql-backup every ${BACKUP_EVERY_H} hours
[Timer]
OnCalendar=*-*-* 00/${BACKUP_EVERY_H}:15:00
Persistent=true
RandomizedDelaySec=120
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now mysql-backup.timer

# ------------------------------------------------- logs + metrics (Ops Agent) --
# The mysql receiver connects as root over the unix socket (auth_socket):
# no monitoring password needs to exist on disk.
if [ -d /etc/google-cloud-ops-agent ]; then
  cat >/etc/google-cloud-ops-agent/config.yaml <<'OPS'
logging:
  receivers:
    mysql_error:
      type: mysql_error
    mysql_slow:
      type: mysql_slow
    mysql_startup:
      type: files
      include_paths: [/var/log/syslog]
  service:
    pipelines:
      mysql:
        receivers: [mysql_error, mysql_slow, mysql_startup]
metrics:
  receivers:
    mysql:
      type: mysql
      endpoint: /var/run/mysqld/mysqld.sock
      username: root
      collection_interval: 60s
  service:
    pipelines:
      mysql:
        receivers: [mysql]
OPS
  chmod 0600 /etc/google-cloud-ops-agent/config.yaml
  systemctl restart google-cloud-ops-agent || true
fi

touch "$STATE/bootstrapped"
echo "mysql-startup finished: role=$ROLE"
